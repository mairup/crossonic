/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/local_library/uuid_v4.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

/// The cover id the scanner assigns to a directory's standalone folder image.
/// Deterministic, so every track of the directory shares one cache entry and a
/// rescan keeps the same id.
String folderCoverIdFor(String directory) =>
    'folder-${sha256.convert(utf8.encode(directory)).toString().substring(0, 40)}';

/// What a single [LocalLibraryScanner.scan] changed in the index.
class ScanReport {
  final int indexed;
  final int updated;
  final int skipped;
  final int unreadable;
  final int removed;
  final int coversExtracted;

  const ScanReport({
    this.indexed = 0,
    this.updated = 0,
    this.skipped = 0,
    this.unreadable = 0,
    this.removed = 0,
    this.coversExtracted = 0,
  });
}

/// Walks a [LocalTreeSource], reads tags and keeps the `local_songs` table in
/// sync with the files that currently exist.
class LocalLibraryScanner {
  final db.Database _database;
  final LocalTreeSource _source;
  final LocalCoverStore? _coverStore;
  final TagReader _tagReader;

  /// Folder-image entries indexed by directory and lowercased basename, built
  /// once at the start of a scan.
  final Map<String, Map<String, LocalTreeEntry>> _imagesByDirectory = {};

  /// Folder covers already read during this scan, keyed by directory. One scan
  /// reuses the result and a rescan starts empty.
  final Map<String, ({String coverId, List<int> bytes})?> _folderCovers = {};

  /// Cover ids whose bytes were already handed to the store during this scan.
  final _storedFolderCovers = <String>{};

  LocalLibraryScanner({
    required this._database,
    required this._source,
    this._coverStore,
    this._tagReader = const AudioMetadataTagReader(),
  });

  /// A cheap fingerprint of a listing: the number of audio files, the newest
  /// modification time and the total size. A resume must tell "same files"
  /// from "something changed" without reading tags or touching the database,
  /// and the newest modification time alone misses a deletion.
  static String fingerprintOf(Iterable<LocalTreeEntry> entries) {
    var count = 0;
    var newest = 0;
    var totalSize = 0;
    for (final entry in entries) {
      count++;
      final modified = entry.lastModified.millisecondsSinceEpoch;
      if (modified > newest) newest = modified;
      totalSize += entry.size;
    }
    return "$count:$newest:$totalSize";
  }

  /// Fills the linking columns of a row indexed before they existed, without
  /// reading the file again: a missing match key is computed from the row's own
  /// tags, and a row the sync downloaded gets its exact link row. One-time per
  /// row, so an upgraded index links on the next scan like a fresh one.
  Future<void> _backfill(db.LocalSongsTableData row) async {
    if (row.matchKey == null && row.state == 'indexed') {
      await SongLinkRepository(database: _database).setMatchKeyOfRow(row);
    }
    final serverSongId = row.serverSongId;
    if (serverSongId == null) return;
    final serverConfigId = scopeServerId(serverSongId);
    if (serverConfigId == null ||
        serverConfigId == AuthRepository.localServerId) {
      return;
    }
    await SongLinkRepository(database: _database).linkExact(
      localUuid: row.uuid,
      serverConfigId: serverConfigId,
      serverSongId: scopeRawId(serverSongId),
    );
  }

  /// The folder image for [directory] and its bytes, read once per scan. Null
  /// when the directory has no cover image or it cannot be read.
  Future<({String coverId, List<int> bytes})?> _folderCover(
    String directory,
  ) async {
    if (_folderCovers.containsKey(directory)) return _folderCovers[directory];
    ({String coverId, List<int> bytes})? result;
    final images = _imagesByDirectory[directory];
    if (images != null) {
      LocalTreeEntry? image;
      for (final name in localFolderImageNames) {
        final candidate = images[name];
        if (candidate != null) {
          image = candidate;
          break;
        }
      }
      if (image != null) {
        try {
          final file = await _source.materialize(image);
          try {
            final bytes = await file.readAsBytes();
            if (bytes.isNotEmpty) {
              result = (coverId: folderCoverIdFor(directory), bytes: bytes);
            }
          } finally {
            if (image.isTemporary) {
              try {
                if (await file.exists()) await file.delete();
              } catch (_) {}
            }
          }
        } catch (e, st) {
          Log.debug(
            "local library scan: unreadable folder cover $directory",
            e: e,
            st: st,
          );
          result = null;
        }
      }
    }
    _folderCovers[directory] = result;
    return result;
  }

  /// Hands [cover]'s bytes to the store once per scan. Returns whether a put
  /// actually happened.
  Future<bool> _storeFolderCover(
    ({String coverId, List<int> bytes}) cover,
  ) async {
    if (!_storedFolderCovers.add(cover.coverId)) return false;
    final store = _coverStore;
    if (store == null) return false;
    await store.putCover(cover.coverId, cover.bytes);
    return true;
  }

  Future<ScanReport> scan({List<LocalTreeEntry>? entries}) async {
    // a resume fingerprints the same listing the scan would walk, so a
    // changed folder costs one walk instead of two
    final listing = entries ?? await _source.list();
    Log.debug("local library scan: ${listing.length} audio files found");


    _imagesByDirectory.clear();
    _folderCovers.clear();
    _storedFolderCovers.clear();
    try {
      for (final image in await _source.listFolderImages()) {
        final directory = p.posix.dirname(image.relativePath);
        _imagesByDirectory.putIfAbsent(
          directory,
          () => {},
        )[p.posix.basename(image.relativePath).toLowerCase()] = image;
      }
    } catch (e, st) {
      Log.debug(
        "local library scan: could not list folder images",
        e: e,
        st: st,
      );
    }

    var indexed = 0;
    var updated = 0;
    var skipped = 0;
    var unreadable = 0;
    var removed = 0;
    var coversExtracted = 0;

    await _database.transaction(() async {
      final now = DateTime.now();
      final rows = await _database.select(_database.localSongsTable).get();
      final existingByPath = {for (final row in rows) row.path: row};
      final seenPaths = <String>{};

      for (final entry in listing) {
        seenPaths.add(entry.relativePath);
        final existing = existingByPath[entry.relativePath];
        if (existing != null &&
            existing.lastModified.millisecondsSinceEpoch ==
                entry.lastModified.millisecondsSinceEpoch) {
          await _backfill(existing);
          if (existing.state == 'indexed' &&
              !existing.hasCover &&
              _coverStore != null) {
            final cover = await _folderCover(
              p.posix.dirname(entry.relativePath),
            );
            if (cover != null) {
              final stored = await _storeFolderCover(cover);
              await (_database.update(
                _database.localSongsTable,
              )..where((t) => t.uuid.equals(existing.uuid))).write(
                db.LocalSongsTableCompanion(
                  hasCover: const Value(true),
                  coverId: Value(cover.coverId),
                ),
              );
              if (stored) coversExtracted++;
            }
          }
          skipped++;
          continue;
        }

        final uuid = existing?.uuid ?? uuidV4();
        File? file;
        try {
          file = await _source.materialize(entry);
          final tags = _tagReader.read(file);
          final embeddedCover = tags.cover;
          var hasCover = embeddedCover != null;
          var coverId = hasCover ? uuid : null;
          ({String coverId, List<int> bytes})? folder;
          if (embeddedCover == null && _coverStore != null) {
            folder = await _folderCover(p.posix.dirname(entry.relativePath));
            if (folder != null) {
              hasCover = true;
              coverId = folder.coverId;
            }
          }
          // rekeying happens for the affected row only; a metadata change
          // rewrites this row's key. The artist fallback mirrors the row's
          // albumArtist column so both sides of the key stay symmetric.
          final matchKey = computeMatchKey(
            artist: tags.artist ?? tags.albumArtist,
            album: tags.album,
            title: tags.title,
            durationMs: tags.durationMs,
          );
          await _database
              .into(_database.localSongsTable)
              .insertOnConflictUpdate(
                db.LocalSongsTableCompanion.insert(
                  uuid: uuid,
                  path: entry.relativePath,
                  contentUri: Value(entry.documentUri),
                  // a rescan must not forget which server song the file was
                  // downloaded from: the sync mapping outlives the tag refresh
                  serverSongId: Value(existing?.serverSongId),
                  matchKey: Value(matchKey),
                  title: Value(tags.title),
                  artist: Value(tags.artist),
                  artists: Value(tags.artists),
                  album: Value(tags.album),
                  albumArtist: Value(tags.albumArtist ?? tags.artist),
                  discNumber: Value(tags.discNumber),
                  trackNumber: Value(tags.trackNumber),
                  year: Value(tags.year),
                  genre: Value(tags.genre),
                  durationMs: Value(tags.durationMs),
                  codec: Value(_codecOf(entry.relativePath)),
                  bitrate: Value(tags.bitrate),
                  sampleRate: Value(tags.sampleRate),
                  hasCover: Value(hasCover),
                  coverId: Value(coverId),
                  state: const Value('indexed'),
                  lastModified: entry.lastModified,
                  fileSize: Value(entry.size),
                  scannedAt: now,
                ),
              );
          if (embeddedCover != null && _coverStore != null) {
            await _coverStore.putCover(uuid, embeddedCover);
            coversExtracted++;
          } else if (folder != null) {
            if (await _storeFolderCover(folder)) coversExtracted++;
          }
          if (existing == null) {
            indexed++;
          } else {
            updated++;
          }
        } catch (e, st) {
          Log.debug(
            "local library scan: unreadable ${entry.relativePath}",
            e: e,
            st: st,
          );
          await _database
              .into(_database.localSongsTable)
              .insertOnConflictUpdate(
                db.LocalSongsTableCompanion.insert(
                  uuid: uuid,
                  path: entry.relativePath,
                  contentUri: Value(entry.documentUri),
                  serverSongId: Value(existing?.serverSongId),
                  matchKey: const Value(null),
                  codec: Value(_codecOf(entry.relativePath)),
                  state: const Value('unreadable'),
                  hasCover: const Value(false),
                  coverId: const Value(null),
                  lastModified: entry.lastModified,
                  fileSize: Value(entry.size),
                  scannedAt: now,
                ),
              );
          unreadable++;
        } finally {
          if (entry.isTemporary && file != null) {
            try {
              if (await file.exists()) await file.delete();
            } catch (_) {}
          }
        }
      }

      final stale = existingByPath.keys.where(
        (path) => !seenPaths.contains(path),
      );
      if (stale.isNotEmpty) {
        await (_database.delete(
          _database.localSongsTable,
        )..where((t) => t.path.isIn(stale.toList()))).go();
        removed += stale.length;
      }
    });

    final report = ScanReport(
      indexed: indexed,
      updated: updated,
      skipped: skipped,
      unreadable: unreadable,
      removed: removed,
      coversExtracted: coversExtracted,
    );
    Log.debug(
      "local library scan finished: indexed=$indexed updated=$updated "
      "skipped=$skipped unreadable=$unreadable removed=$removed "
      "covers=$coversExtracted",
    );
    return report;
  }
}

/// The container format of [path]: its extension, lowercased.
String? _codecOf(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) return null;
  return path.substring(dot + 1).toLowerCase();
}
