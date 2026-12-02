/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/local_library/uuid_v4.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';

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

  LocalLibraryScanner({
    required this._database,
    required this._source,
    this._coverStore,
    this._tagReader = const AudioMetadataTagReader(),
  });

  Future<ScanReport> scan() async {
    final entries = await _source.list();
    Log.debug("local library scan: ${entries.length} audio files found");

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

      for (final entry in entries) {
        seenPaths.add(entry.relativePath);
        final existing = existingByPath[entry.relativePath];
        if (existing != null &&
            existing.lastModified.millisecondsSinceEpoch ==
                entry.lastModified.millisecondsSinceEpoch) {
          skipped++;
          continue;
        }

        final uuid = existing?.uuid ?? uuidV4();
        File? file;
        try {
          file = await _source.materialize(entry);
          final tags = _tagReader.read(file);
          final hasCover = tags.cover != null;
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
                  coverId: Value(hasCover ? uuid : null),
                  state: const Value('indexed'),
                  lastModified: entry.lastModified,
                  fileSize: Value(entry.size),
                  scannedAt: now,
                ),
              );
          if (hasCover && _coverStore != null) {
            await _coverStore.putCover(uuid, tags.cover!);
            coversExtracted++;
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
