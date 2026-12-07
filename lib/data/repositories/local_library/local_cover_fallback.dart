/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:isolate';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart'
    show folderCoverIdFor;
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Re-derives a local cover's bytes from the music files when the cover cache
/// lost them.
///
/// A cover row outlives its cache file (the OS clears an app's cache
/// directory, rows survive) and a local cover has no server to re-fetch it
/// from, so without this the album would show a placeholder forever. The
/// fallback runs behind [CoverRepository] as its [LocalCoverProvider]: cache
/// first, and on a miss for a locally owned id one attempt per `(coverId,
/// size)` per run to re-read the art from the source it came from — the
/// track's embedded art, or the album directory's folder image. The read path
/// never *depends* on the folder file: the cache and the embedded art come
/// first, the folder image is the last resort for albums that only carry
/// `cover.jpg`.
///
/// Remote (server-scoped) ids are never re-derived here; they belong to the
/// server that owns them.
class LocalCoverFallback implements LocalCoverReader {
  final CoverRepository cache;
  final db.Database database;
  final LocalLibrarySource library;
  final TagReader tagReader;
  final SyncFolderSafClient? saf;

  /// The `(coverId, size)` pairs already re-derived this run: a tile rebuild
  /// storm must not re-read a 30 MB FLAC for every frame.
  final Set<String> _tried = {};

  LocalCoverFallback({
    required this.cache,
    required this.database,
    required this.library,
    this.tagReader = const AudioMetadataTagReader(),
    this.saf,
  });

  @override
  Future<Uint8List?> readCoverBytes(String coverId, int size) async {
    final cached = await cache.readCoverBytes(coverId, size);
    if (cached != null) return cached;

    // only locally owned ids are re-derived from files: a scoped-local id or
    // an unscoped one (playlist covers and song rows carry the raw id); a
    // remote server id is the server's to serve
    final serverId = scopeServerId(coverId);
    if (serverId != null && serverId != AuthRepository.localServerId) {
      return null;
    }

    if (!_tried.add('$coverId\t$size')) return null;

    final row = await _resolveRow(coverId);
    if (row == null) return null;

    // the scanner gave a track the directory's art (folder id) or its own
    // embedded art (uuid); mirror that repair order so the album's one art
    // source is read first
    final dir = p.posix.dirname(row.path);
    final folderArtFirst = scopeRawId(coverId) == folderCoverIdFor(dir);

    final bytes = folderArtFirst
        ? await _readFolderImage(row, dir) ?? await _readEmbeddedArt(row)
        : await _readEmbeddedArt(row) ?? await _readFolderImage(row, dir);
    if (bytes == null || bytes.isEmpty) return null;

    try {
      await cache.putCover(coverId, bytes, size: size, evict: false);
    } catch (e, st) {
      // a store failure must not lose the bytes: the caller (WebHelper)
      // stores them again and the next run re-derives
      Log.debug(
        "local cover fallback: could not cache re-derived art for $coverId",
        e: e,
        st: st,
      );
    }
    return bytes;
  }

  /// The indexed row the cover id belongs to: the track whose uuid is the id,
  /// or any track of the directory whose folder art the id names.
  Future<db.LocalSongsTableData?> _resolveRow(String coverId) async {
    final rawId = scopeRawId(coverId);
    final rows =
        await (database.select(database.localSongsTable)
              ..where(
                (t) =>
                    t.state.equals('indexed') &
                    (t.uuid.equals(rawId) | t.coverId.equals(rawId)),
              ))
            .get();
    return rows.isEmpty ? null : rows.first;
  }

  /// The art embedded in the row's audio file, or null when the file is gone,
  /// unreadable or carries no picture.
  Future<Uint8List?> _readEmbeddedArt(db.LocalSongsTableData row) async {
    final source = treeSourceFor(library.folder, saf: saf);
    if (source == null) return null;
    final temporary = source is SafTreeSource;
    File? file;
    try {
      file = await source.materialize(
        LocalTreeEntry(
          relativePath: row.path,
          documentUri: row.contentUri,
          lastModified: row.lastModified,
          size: row.fileSize ?? 0,
          isTemporary: temporary,
        ),
      );
      if (!temporary && !await file.exists()) return null;
      // the parse and the picture decode run off the UI isolate whenever the
      // default reader is in use (a custom reader may capture closures); web
      // has no isolates and stays inline
      final path = file.path;
      final tags = kIsWeb || tagReader is! AudioMetadataTagReader
          ? tagReader.read(file)
          : await Isolate.run(() => readLocalTagsFromFile(path));
      final cover = tags.cover;
      if (cover == null || cover.isEmpty) return null;
      return cover;
    } catch (e, st) {
      Log.debug(
        "local cover fallback: could not read embedded art for ${row.path}",
        e: e,
        st: st,
      );
      return null;
    } finally {
      if (temporary && file != null) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
  }

  /// The album directory's standalone folder image (`cover.jpg` and friends,
  /// in [localFolderImageNames] order), or null when the directory carries
  /// none. A targeted lookup — direct stats for a plain folder, one document
  /// walk per candidate for a SAF tree — never a full library walk.
  Future<Uint8List?> _readFolderImage(
    db.LocalSongsTableData row,
    String dir,
  ) async {
    final folder = library.folder;
    if (folder == null || folder.isEmpty) return null;
    final root = dir == '.' || dir.isEmpty ? '' : p.joinAll(dir.split('/'));
    if (folder.startsWith('content://')) {
      final client = saf ?? MethodChannelSyncFolderSaf();
      final source = SafTreeSource(client, folder);
      for (final name in localFolderImageNames) {
        final relativePath = root.isEmpty ? name : '$root/$name';
        final entry = await client.findDocument(
          treeUri: folder,
          relativePath: relativePath,
        );
        if (entry == null) continue;
        File? file;
        try {
          file = await source.materialize(
            LocalTreeEntry(
              relativePath: entry.relativePath,
              documentUri: entry.documentUri,
              lastModified: entry.lastModified,
              size: entry.size,
              isTemporary: true,
            ),
          );
          final bytes = await file.readAsBytes();
          if (bytes.isNotEmpty) return Uint8List.fromList(bytes);
        } catch (e, st) {
          Log.debug(
            "local cover fallback: could not read folder image $relativePath",
            e: e,
            st: st,
          );
        } finally {
          if (file != null) {
            try {
              if (await file.exists()) await file.delete();
            } catch (_) {}
          }
        }
      }
      return null;
    }
    for (final name in localFolderImageNames) {
      final file = File(
        root.isEmpty
            ? p.join(folder, name)
            : p.join(folder, root, name),
      );
      try {
        if (!await file.exists()) continue;
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) return Uint8List.fromList(bytes);
      } catch (e, st) {
        Log.debug(
          "local cover fallback: could not read folder image ${file.path}",
          e: e,
          st: st,
        );
      }
    }
    return null;
  }
}