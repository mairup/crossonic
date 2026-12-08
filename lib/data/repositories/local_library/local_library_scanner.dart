/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/scan_worker.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/local_library/uuid_v4.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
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
  static const int _dbBatchSize = 50;
  static const int _deleteChunkSize = 500;

  final db.Database _database;
  final LocalTreeSource _source;
  final LocalCoverStore? _coverStore;
  final TagReader _tagReader;

  /// The tag-reading isolate, null in tests and on web: the scan then reads
  /// inline exactly as before. Created and disposed per scan by
  /// [LocalLibrarySource], never shared across passes.
  final ScanWorker? worker;

  /// Folder-image entries indexed by directory and lowercased basename, built
  /// once at the start of a scan.
  final Map<String, Map<String, LocalTreeEntry>> _imagesByDirectory = {};

  /// Folder covers already read during this scan, keyed by directory. One scan
  /// reuses the result and a rescan starts empty.
  final Map<String, ({String coverId, List<int> bytes})?> _folderCovers = {};

  /// Cover ids whose bytes were already handed to the store during this scan.
  final _storedFolderCovers = <String>{};

  /// Phase instrumentation of one scan pass. The scanner is created per
  /// scan, so these accumulate within a single pass and are logged once at
  /// debug level when [scan] finishes — evidence for where a slow scan
  /// spends its time, not guesswork.
  final Stopwatch _tagsWatch = Stopwatch();
  final Stopwatch _coversWatch = Stopwatch();
  final Stopwatch _dbWatch = Stopwatch();
  int _tagFiles = 0;
  int _coverBytes = 0;

  LocalLibraryScanner({
    required this._database,
    required this._source,
    this._coverStore,
    this._tagReader = const AudioMetadataTagReader(),
    this.worker,
    this.folderKey,
  });

  /// The library folder's key (path or SAF grant URI), recorded as this
  /// folder's server provenance when a scan backfills a row the sync
  /// downloaded. Null in tests and while no folder is set.
  final String? folderKey;

  /// Whether this scan already recorded the folder's provenance: one upsert
  /// per scan, not one per backfilled row.
  bool _provenanceRecorded = false;

  /// A cheap fingerprint of a listing (audio files and standalone folder cover
  /// images). A resume must tell "same files" from "something changed" without
  /// reading tags or touching the database.
  static String fingerprintOf(
    Iterable<LocalTreeEntry> entries, {
    Iterable<LocalTreeEntry> folderImages = const [],
  }) {
    String digest(Iterable<LocalTreeEntry> items) {
      final parts = <String>[
        for (final entry in items)
          "${entry.relativePath}\u0000"
              "${entry.lastModified.millisecondsSinceEpoch}\u0000"
              "${entry.size}",
      ]..sort();
      return sha256.convert(utf8.encode(parts.join("\n"))).toString();
    }

    return "${digest(entries)}:${digest(folderImages)}";
  }

  /// Listings above this size get their fingerprint computed off the UI
  /// isolate; smaller ones stay inline (the spawn would cost more than the
  /// digest).
  static const int _fingerprintIsolateThreshold = 500;

  /// [fingerprintOf] for a large listing, computed inside [Isolate.run]:
  /// only the (relativePath, mtimeMs, size) records the digest reads cross
  /// the port. The digest is byte-identical to the inline one, so a
  /// fingerprint computed under either path compares equal — the threshold
  /// may move between two scans of the same folder.
  static Future<String> fingerprintOfIsolate(
    List<LocalTreeEntry> entries, {
    List<LocalTreeEntry> folderImages = const [],
  }) {
    if (kIsWeb ||
        entries.length + folderImages.length <=
            _fingerprintIsolateThreshold) {
      return Future.value(
        fingerprintOf(entries, folderImages: folderImages),
      );
    }
    final audioRecords = [
      for (final entry in entries)
        (
          entry.relativePath,
          entry.lastModified.millisecondsSinceEpoch,
          entry.size,
        ),
    ];
    final imageRecords = [
      for (final entry in folderImages)
        (
          entry.relativePath,
          entry.lastModified.millisecondsSinceEpoch,
          entry.size,
        ),
    ];
    return Isolate.run(
      () => _fingerprintFromRecords(audioRecords, imageRecords),
    );
  }

  static String _fingerprintFromRecords(
    List<(String, int, int)> audioRecords,
    List<(String, int, int)> imageRecords,
  ) {
    String digest(List<(String, int, int)> records) {
      final parts = <String>[
        for (final (path, mtime, size) in records)
          "$path\u0000$mtime\u0000$size",
      ]..sort();
      return sha256.convert(utf8.encode(parts.join("\n"))).toString();
    }

    return "${digest(audioRecords)}:${digest(imageRecords)}";
  }

  /// Fills the linking columns of a row indexed before they existed, without
  /// reading the file again: a missing match key is computed from the row's own
  /// tags, and a row the sync downloaded gets its exact link row. One-time per
  /// row, so an upgraded index links on the next scan like a fresh one.
  Future<void> _backfill(db.LocalSongsTableData row) async {
    final links = SongLinkRepository(database: _database);
    if (row.matchKey == null && row.state == 'indexed') {
      await links.setMatchKeyOfRow(row);
    }
    final serverSongId = row.serverSongId;
    if (serverSongId == null) return;
    final serverConfigId = scopeServerId(serverSongId);
    if (serverConfigId == null ||
        serverConfigId == AuthRepository.localServerId) {
      return;
    }
    final rawSongId = scopeRawId(serverSongId);
    // A row the sync downloaded names the server this folder belongs to:
    // record the binding once per scan so a re-sync matches the files that
    // are already here instead of downloading them again.
    final key = folderKey;
    if (!_provenanceRecorded && key != null && key.isNotEmpty) {
      _provenanceRecorded = true;
      await FolderProvenanceRepository(database: _database).record(
        key,
        serverConfigId,
      );
    }
    if (await links.localUuidForServerSong(serverConfigId, rawSongId) ==
        row.uuid) {
      return;
    }
    await links.linkExact(
      localUuid: row.uuid,
      serverConfigId: serverConfigId,
      serverSongId: rawSongId,
    );
  }

  /// Removes non-exact fuzzy links for [uuid] when its match key changes or the
  /// file becomes unreadable, while preserving any exact sync download link.
  Future<void> _pruneFuzzyLinks(
    String uuid,
    String? exactScopedServerSongId,
  ) async {
    final exactServerConfigId = exactScopedServerSongId == null
        ? null
        : scopeServerId(exactScopedServerSongId);
    final exactRawSongId = exactScopedServerSongId == null
        ? null
        : scopeRawId(exactScopedServerSongId);
    if (exactServerConfigId != null &&
        exactServerConfigId != AuthRepository.localServerId) {
      await (_database.delete(_database.songLinksTable)..where(
            (t) =>
                t.localUuid.equals(uuid) &
                (t.serverConfigId.equals(exactServerConfigId) &
                        t.serverSongId.equals(exactRawSongId!))
                    .not(),
          ))
          .go();
    } else {
      await (_database.delete(
        _database.songLinksTable,
      )..where((t) => t.localUuid.equals(uuid))).go();
    }
  }

  LocalTreeEntry? _bestFolderImage(String directory) {
    final images = _imagesByDirectory[directory];
    if (images == null) return null;
    for (final name in localFolderImageNames) {
      final candidate = images[name];
      if (candidate != null) return candidate;
    }
    return null;
  }

  /// The folder image for [directory] and its bytes, read once per scan. Null
  /// when the directory has no cover image or it cannot be read.
  Future<({String coverId, List<int> bytes})?> _folderCover(
    String directory,
  ) async {
    if (_folderCovers.containsKey(directory)) return _folderCovers[directory];
    ({String coverId, List<int> bytes})? result;
    final image = _bestFolderImage(directory);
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
    _folderCovers[directory] = result;
    return result;
  }

  /// Hands [cover]'s bytes to the store once per scan. Returns whether a put
  /// actually happened: false for a duplicate (an earlier track of the
  /// directory already stored them — the bytes are in the store), for a
  /// missing store, and for a failed one. A store failure must never abort
  /// the scan: the row simply stays without a cover id and the read-time
  /// fallback can still re-derive the art from the files.
  Future<bool> _storeFolderCover(
    ({String coverId, List<int> bytes}) cover,
  ) async {
    final store = _coverStore;
    if (store == null) return false;
    if (!_storedFolderCovers.add(cover.coverId)) return false;
    _coversWatch.start();
    _coverBytes += cover.bytes.length;
    try {
      await store.putCover(cover.coverId, cover.bytes);
      return true;
    } catch (e, st) {
      // the id is not marked as stored, so a later scan retries the put
      _storedFolderCovers.remove(cover.coverId);
      Log.debug(
        "local library scan: could not store folder cover ${cover.coverId}",
        e: e,
        st: st,
      );
      return false;
    } finally {
      _coversWatch.stop();
    }
  }

  /// Re-reads the art behind [row] when its cached bytes are gone. A cover
  /// row outlives its cache file (Android clears the cache directory on
  /// storage pressure) and a local cover has no server to ask, so the only
  /// recovery is the source itself: the art the row was originally given —
  /// the album directory's folder image, or the track's embedded art — and
  /// the other one only as a fallback. Returns the row update, or null when
  /// no art can be recovered.
  Future<
    ({String uuid, bool hasCover, String? coverId, DateTime scannedAt})?
  >
  _repairLocalCover(
    db.LocalSongsTableData row,
    LocalTreeEntry entry,
    DateTime now,
  ) async {
    final store = _coverStore;
    if (store == null) return null;
    if (await store.hasReadyCover(row.coverId ?? row.uuid)) return null;
    final dir = p.posix.dirname(entry.relativePath);

    Future<({String uuid, bool hasCover, String? coverId, DateTime scannedAt})?>
    fromFolderArt() async {
      final cover = await _folderCover(dir);
      if (cover == null || !await _storeFolderCover(cover)) return null;
      return (
        uuid: row.uuid,
        hasCover: true,
        coverId: cover.coverId,
        scannedAt: now,
      );
    }

    Future<({String uuid, bool hasCover, String? coverId, DateTime scannedAt})?>
    fromEmbeddedArt() async {
      File? file;
      try {
        file = await _source.materialize(entry);
        final tags = _tagReader.read(file);
        final bytes = tags.cover;
        if (bytes == null || bytes.isEmpty) return null;
        await store.putCover(row.uuid, bytes);
        return (
          uuid: row.uuid,
          hasCover: true,
          coverId: row.uuid,
          scannedAt: now,
        );
      } catch (e, st) {
        Log.debug(
          "local library scan: could not repair cover for ${entry.relativePath}",
          e: e,
          st: st,
        );
        return null;
      } finally {
        if (file != null && entry.isTemporary) {
          try {
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
      }
    }

    // Folder art needs no tag read, so it goes first when the row was given
    // the directory's art; an embedded-art row keeps its own bytes.
    if (row.coverId == folderCoverIdFor(dir)) {
      return await fromFolderArt() ?? await fromEmbeddedArt();
    }
    return await fromEmbeddedArt() ?? await fromFolderArt();
  }

  Future<List<LocalTreeEntry>> _safeListFolderImages() async {
    try {
      return await _source.listFolderImages();
    } catch (e, st) {
      Log.debug(
        "local library scan: could not list folder images",
        e: e,
        st: st,
      );
      return const [];
    }
  }

  Future<ScanReport> scan({
    List<LocalTreeEntry>? entries,
    List<LocalTreeEntry>? folderImages,
    DateTime? listingStartedAt,
  }) async {
    final startedAt =
        listingStartedAt ?? (entries == null ? DateTime.now() : null);
    // a resume fingerprints the same listing the scan would walk, so a
    // changed folder costs one walk instead of two
    final listing = entries ?? await _source.list();
    Log.debug("local library scan: ${listing.length} audio files found");

    _imagesByDirectory.clear();
    _folderCovers.clear();
    _storedFolderCovers.clear();
    final images = folderImages ?? await _safeListFolderImages();
    for (final image in images) {
      final directory = p.posix.dirname(image.relativePath);
      _imagesByDirectory.putIfAbsent(
        directory,
        () => {},
      )[p.posix.basename(image.relativePath).toLowerCase()] = image;
    }

    var indexed = 0;
    var updated = 0;
    var skipped = 0;
    var unreadable = 0;
    var removed = 0;
    var coversExtracted = 0;

    final now = DateTime.now();
    final rows = await _database.select(_database.localSongsTable).get();
    final existingByPath = {for (final row in rows) row.path: row};
    final seenPaths = <String>{};

    final pendingUpserts = <db.LocalSongsTableCompanion>[];
    final pendingCoverUpdates =
        <({String uuid, bool hasCover, String? coverId, DateTime scannedAt})>[];
    final pendingBackfills = <db.LocalSongsTableData>[];
    final pendingFuzzyPrunes = <({String uuid, String? exactServerSongId})>[];

    final phaseWatch = Stopwatch()..start();
    var filesSinceYield = 0;

    /// Yields to the event loop every [_dbBatchSize] files: the pass is
    /// IO-bound and the scan worker provides the parallelism, the yield only
    /// keeps the UI event loop breathing between batches (also when a stretch
    /// indexes nothing and no flush is due).
    Future<void> yieldPass() async {
      if (++filesSinceYield < _dbBatchSize) return;
      filesSinceYield = 0;
      await Future<void>.delayed(Duration.zero);
    }

    Future<void> flushBatch() async {
      if (pendingUpserts.isEmpty &&
          pendingCoverUpdates.isEmpty &&
          pendingBackfills.isEmpty &&
          pendingFuzzyPrunes.isEmpty) {
        return;
      }
      final upserts = List<db.LocalSongsTableCompanion>.of(pendingUpserts);
      final coverUpdates = List.of(pendingCoverUpdates);
      final backfills = List<db.LocalSongsTableData>.of(pendingBackfills);
      final fuzzyPrunes = List.of(pendingFuzzyPrunes);
      pendingUpserts.clear();
      pendingCoverUpdates.clear();
      pendingBackfills.clear();
      pendingFuzzyPrunes.clear();

      _dbWatch.start();
      await _database.transaction(() async {
        for (final companion in upserts) {
          await _database
              .into(_database.localSongsTable)
              .insertOnConflictUpdate(companion);
        }
        for (final update in coverUpdates) {
          await (_database.update(
            _database.localSongsTable,
          )..where((t) => t.uuid.equals(update.uuid))).write(
            db.LocalSongsTableCompanion(
              hasCover: Value(update.hasCover),
              coverId: Value(update.coverId),
              scannedAt: Value(update.scannedAt),
            ),
          );
        }
        for (final row in backfills) {
          await _backfill(row);
        }
        for (final prune in fuzzyPrunes) {
          await _pruneFuzzyLinks(prune.uuid, prune.exactServerSongId);
        }
      });
      _dbWatch.stop();
    }

    int pendingCount() =>
        pendingUpserts.length +
        pendingCoverUpdates.length +
        pendingBackfills.length +
        pendingFuzzyPrunes.length;

    for (final entry in listing) {
      seenPaths.add(entry.relativePath);
      final existing = existingByPath[entry.relativePath];
      if (existing != null &&
          existing.lastModified.millisecondsSinceEpoch ==
              entry.lastModified.millisecondsSinceEpoch &&
          existing.fileSize == entry.size) {
        if ((existing.matchKey == null && existing.state == 'indexed') ||
            existing.serverSongId != null) {
          pendingBackfills.add(existing);
        }
        if (existing.state == 'indexed') {
          final dir = p.posix.dirname(entry.relativePath);
          final expectedFolderId = folderCoverIdFor(dir);
          final bestImage = _bestFolderImage(dir);
          if (!existing.hasCover && _coverStore != null && bestImage != null) {
            final cover = await _folderCover(dir);
            if (cover != null) {
              if (await _storeFolderCover(cover)) coversExtracted++;
              pendingCoverUpdates.add((
                uuid: existing.uuid,
                hasCover: true,
                coverId: cover.coverId,
                scannedAt: now,
              ));
            }
          } else if (existing.hasCover &&
              existing.coverId == expectedFolderId) {
            if (bestImage == null) {
              pendingCoverUpdates.add((
                uuid: existing.uuid,
                hasCover: false,
                coverId: null,
                scannedAt: now,
              ));
            } else if (_coverStore != null &&
                bestImage.lastModified.isAfter(existing.scannedAt)) {
              final cover = await _folderCover(dir);
              if (cover != null) {
                if (await _storeFolderCover(cover)) coversExtracted++;
                pendingCoverUpdates.add((
                  uuid: existing.uuid,
                  hasCover: true,
                  coverId: cover.coverId,
                  scannedAt: now,
                ));
              } else {
                pendingCoverUpdates.add((
                  uuid: existing.uuid,
                  hasCover: false,
                  coverId: null,
                  scannedAt: now,
                ));
              }
            }
          }
        }
        // A local cover whose cache file was evicted (the OS clears an app's
        // cache directory; the rows survive) has no bytes any more, and a
        // local cover has no server to re-fetch from — that album would show
        // a placeholder forever. Re-extract it here, while the listing is
        // already in hand; folder art first, embedded art only if needed.
        if (existing.state == 'indexed' &&
            existing.hasCover &&
            _coverStore != null) {
          final repaired = await _repairLocalCover(existing, entry, now);
          if (repaired != null) {
            pendingCoverUpdates.add(repaired);
            coversExtracted++;
          }
        }
        skipped++;
        if (pendingCount() >= _dbBatchSize) {
          await flushBatch();
        } else {
          await yieldPass();
        }
        continue;
      }

      final uuid = existing?.uuid ?? uuidV4();
      File? file;
      try {
        file = await _source.materialize(entry);
        final tags = await _readTags(file);
        final embeddedCover = tags.cover;
        // hasCover/coverId record that the track has art. Embedded art names
        // the carrying file even without a store (the read-time fallback
        // re-reads the file's picture); folder art is claimed only when its
        // bytes reached the store (see below).
        var hasCover = embeddedCover != null;
        String? coverId = hasCover ? uuid : null;
        if (embeddedCover != null) {
          if (_coverStore != null) {
            // a cover-store failure must not abort the row into unreadable:
            // the file is indexed, the art is simply not cached this pass
            _coversWatch.start();
            _coverBytes += embeddedCover.length;
            try {
              await _coverStore.putCover(uuid, embeddedCover);
              coversExtracted++;
            } catch (e, st) {
              Log.debug(
                "local library scan: could not store cover for ${entry.relativePath}",
                e: e,
                st: st,
              );
            } finally {
              _coversWatch.stop();
            }
          }
        } else {
          final folder = await _folderCover(
            p.posix.dirname(entry.relativePath),
          );
          if (folder != null) {
            if (await _storeFolderCover(folder)) coversExtracted++;
            // the cover id is claimed only when the bytes are in the store:
            // a fresh put this scan, or an earlier track of the directory
            // that already stored them. A failed store leaves the row
            // without art (the read-time fallback can still re-derive the
            // folder image, but the scan does not claim it).
            if (_storedFolderCovers.contains(folder.coverId)) {
              hasCover = true;
              coverId = folder.coverId;
            }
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
        pendingUpserts.add(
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
        if (existing != null && existing.matchKey != matchKey) {
          pendingFuzzyPrunes.add((
            uuid: uuid,
            exactServerSongId: existing.serverSongId,
          ));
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
        pendingUpserts.add(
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
        if (existing != null) {
          pendingFuzzyPrunes.add((
            uuid: uuid,
            exactServerSongId: existing.serverSongId,
          ));
        }
        unreadable++;
      } finally {
        if (entry.isTemporary && file != null) {
          try {
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
      }

      if (pendingCount() >= _dbBatchSize) {
        await flushBatch();
      } else {
        await yieldPass();
      }
    }

    await flushBatch();

    final stale = existingByPath.entries
        .where(
          (entry) =>
              !seenPaths.contains(entry.key) &&
              (startedAt == null ||
                  entry.value.scannedAt.microsecondsSinceEpoch <=
                      startedAt.microsecondsSinceEpoch),
        )
        .map((entry) => entry.key)
        .toList();
    if (stale.isNotEmpty) {
      for (var i = 0; i < stale.length; i += _deleteChunkSize) {
        final end = i + _deleteChunkSize;
        final chunk = stale.sublist(i, end > stale.length ? stale.length : end);
        await _database.transaction(() async {
          await (_database.delete(
            _database.localSongsTable,
          )..where((t) => t.path.isIn(chunk))).go();
        });
      }
      removed += stale.length;
    }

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
    phaseWatch.stop();
    Log.debug(
      "local library scan phases: total=${phaseWatch.elapsedMilliseconds}ms "
      "tags=${_tagsWatch.elapsedMilliseconds}ms/$_tagFiles files "
      "covers=${_coversWatch.elapsedMilliseconds}ms/$_coverBytes bytes "
      "db=${_dbWatch.elapsedMilliseconds}ms worker=${worker != null}",
    );
    return report;
  }

  /// Reads the tags of a materialized [file]: through the scan worker when
  /// one is attached (the parse and the embedded-art decode then run off the
  /// UI isolate), inline otherwise. A worker hiccup (timeout, restart,
  /// fallback) answers null and the file is read inline, so a pass never
  /// stalls on the worker; a parse error inside the worker is the file's own
  /// and propagates like an inline one. The worker always reads with the
  /// default [AudioMetadataTagReader]; an injected test reader implies no
  /// worker.
  Future<LocalTags> _readTags(File file) async {
    _tagsWatch.start();
    _tagFiles++;
    try {
      final worker = this.worker;
      if (worker == null) return _tagReader.read(file);
      final result = await worker.read(file.path);
      if (result == null) return _tagReader.read(file);
      final tags = result.tags;
      if (tags != null) return tags;
      throw StateError(result.error ?? 'unreadable ${file.path}');
    } finally {
      _tagsWatch.stop();
    }
  }
}

/// The container format of [path]: its extension, lowercased.
String? _codecOf(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) return null;
  return path.substring(dot + 1).toLowerCase();
}