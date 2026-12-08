/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crossonic/data/repositories/local_library/local_aggregate_writer.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart'
    show folderCoverIdFor;
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/sync_folder_target.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/local_library/tag_writer.dart';
import 'package:crossonic/data/repositories/local_library/uuid_v4.dart';
import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/sync_layout.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// The name of the standalone cover a synced album directory carries, so other
/// players in the same folder find the art without reading the tags.
const syncAlbumCoverFileName = 'cover.jpg';

/// Supplies cover bytes for a cover id (the server's cover, or a local file's
/// embedded art). Returns null when no art is available.
typedef CoverBytesLoader = Future<List<int>?> Function(String coverId);

/// [bytes] as JPEG: a JPEG source is kept verbatim, anything else is decoded
/// and re-encoded (an undecodable payload is returned unchanged, so a cover is
/// never lost to a codec the app cannot read).
List<int> syncAlbumCoverJpeg(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8) return bytes;
  final image = img.decodeImage(Uint8List.fromList(bytes));
  if (image == null) return bytes;
  return img.encodeJpg(image, quality: 90);
}

/// Where a written song landed.
class SyncWriteResult {
  const SyncWriteResult({
    required this.uuid,
    required this.relativePath,
    required this.location,
  });

  /// The local identity of the file (the `local_songs` primary key).
  final String uuid;

  /// The layout path relative to the sync folder root.
  final String relativePath;

  /// The absolute path, or the SAF content URI the provider assigned.
  final String location;
}

/// Writes downloaded songs into the sync folder in the human-first layout
/// with embedded tags, and keeps the `local_songs` mapping authoritative.
///
/// The mapping is the only thing the app reads: it never parses a file name.
/// Every write embeds the song's tags (server streams carry none), stores the
/// file at [syncRelativePath] and upserts the row keyed by the server song id,
/// so a rescan, a re-sync or a migration converge on one row per song.
class SyncLibraryWriter {
  SyncLibraryWriter({
    required this._database,
    required this._folder,
    this._tagWriter = const EmbeddingMetadataWriter(),
    this._coverBytes,
    this._tagReader = const AudioMetadataTagReader(),
    String Function()? newUuid,
    this._folderRoot,
  }) : _newUuid = newUuid ?? uuidV4;

  final db.Database _database;
  final SyncFolderTarget _folder;
  final MetadataWriter _tagWriter;
  final CoverBytesLoader? _coverBytes;
  final TagReader _tagReader;
  final String Function() _newUuid;

  /// The sync folder setting this writer writes into (a plain path or an SAF
  /// tree URI), used to record the folder's server provenance next to the
  /// download mapping. Null in tests and for writers with no folder to name.
  final String? _folderRoot;

  /// Embeds [song]'s tags into [source] and writes it to the layout path.
  ///
  /// [extension] is the extension of the bytes actually downloaded (a leading
  /// dot, e.g. `.mp3`); it wins over the song's reported suffix so the file
  /// name matches what the server really served. [source] is never modified.
  Future<SyncWriteResult> writeSong(
    Song song,
    File source, {
    String? extension,
  }) async {
    final baseRelativePath = syncRelativePath(song, extension: extension);
    final tagged = File(
      '${source.path}.crossonic-tagged-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await _embedTags(source, tagged, song, extension: extension);
      final byServer = await _findByServer(song.id);
      final targetPath = await _resolveTargetPath(
        song,
        baseRelativePath,
        byServer,
      );
      final existingAtTarget = byServer != null
          ? (byServer.path == targetPath ? byServer : null)
          : await _findByPath(targetPath);
      final uuid = byServer?.uuid ?? existingAtTarget?.uuid ?? _newUuid();
      final written = await _folder.writeFile(
        targetPath,
        tagged,
        existingLocation: existingAtTarget?.contentUri,
      );
      // the album cover is written before the row upsert so the row can
      // record the art: a completed download shows its album art before the
      // next scan re-indexes it
      ({bool hasCover, String? directory}) cover;
      try {
        cover = await _writeAlbumCover(song, source);
      } catch (e, st) {
        Log.debug(
          "could not write the album cover for ${song.id}",
          e: e,
          st: st,
        );
        cover = (hasCover: false, directory: null);
      }
      await _upsert(uuid, song, targetPath, written, extension, cover: cover);
      if (byServer != null && byServer.path != targetPath) {
        try {
          final oldLocation =
              byServer.contentUri ??
              (await _folder.fileAt(byServer.path))?.location;
          if (oldLocation != null) {
            await _folder.delete(oldLocation);
          }
        } catch (e, st) {
          Log.debug(
            "could not delete old sync file '${byServer.path}' for ${song.id}",
            e: e,
            st: st,
          );
        }
      }
      Log.debug(
        "sync wrote ${song.id} to '${written.relativePath}' (uuid $uuid)",
      );
      return SyncWriteResult(
        uuid: uuid,
        relativePath: targetPath,
        location: written.location,
      );
    } finally {
      if (await tagged.exists()) {
        try {
          await tagged.delete();
        } catch (_) {}
      }
    }
  }

  Future<db.LocalSongsTableData?> _findByServer(String serverSongId) =>
      (_database.select(
        _database.localSongsTable,
      )..where((t) => t.serverSongId.equals(serverSongId))).getSingleOrNull();

  /// Embeds [song]'s tags into the tagged copy of [source].
  ///
  /// The write is a whole-file read plus a container rewrite, so it runs off
  /// the UI isolate whenever the default [EmbeddingMetadataWriter] is in
  /// use: a custom writer may capture closures and cannot cross a port, and
  /// web has no isolates — both stay inline. The song's lazy collections
  /// (a DB row's `.map()` results hold closures) are materialised into
  /// concrete lists so only plain data rides the isolate message.
  Future<void> _embedTags(
    File source,
    File tagged,
    Song song, {
    String? extension,
  }) async {
    if (kIsWeb || _tagWriter is! EmbeddingMetadataWriter) {
      _tagWriter.write(source, tagged, song, extension: extension);
      return;
    }
    final sendable = Song(
      id: song.id,
      coverId: song.coverId,
      title: song.title,
      displayArtist: song.displayArtist,
      artists: song.artists.toList(),
      album: song.album,
      genres: song.genres.toList(),
      duration: song.duration,
      bpm: song.bpm,
      trackNr: song.trackNr,
      discNr: song.discNr,
      trackGain: song.trackGain,
      albumGain: song.albumGain,
      fallbackGain: song.fallbackGain,
      originalDate: song.originalDate,
      releaseDate: song.releaseDate,
      contentType: song.contentType,
      sampleRate: song.sampleRate,
      bitDepth: song.bitDepth,
      bitRate: song.bitRate,
      size: song.size,
      suffix: song.suffix,
    );
    final sourcePath = source.path;
    final taggedPath = tagged.path;
    await _embedTagsInIsolate(sourcePath, taggedPath, sendable, extension);
  }

  /// The tag write inside [Isolate.run]. A static function on purpose: the
  /// closure it spawns captures only its sendable arguments — a closure
  /// written inside an instance method or another closure would drag `this`
  /// (and with it the database connection, which cannot cross a port) into
  /// the isolate message. Same reason as `web_helper.dart`'s resize helper.
  static Future<void> _embedTagsInIsolate(
    String sourcePath,
    String taggedPath,
    Song sendable,
    String? extension,
  ) {
    return Isolate.run(() {
      const EmbeddingMetadataWriter().write(
        File(sourcePath),
        File(taggedPath),
        sendable,
        extension: extension,
      );
    });
  }

  /// The embedded-art read inside [Isolate.run]; see [_embedTagsInIsolate]
  /// for why this lives in a static function.
  static Future<Uint8List?> _readEmbeddedCoverBytes(String path) {
    return Isolate.run(() => readLocalTagsFromFile(path).cover);
  }

  /// The cover JPEG decode/re-encode inside [Isolate.run]; see
  /// [_embedTagsInIsolate] for why this lives in a static function.
  static Future<List<int>> _reencodeCoverJpeg(List<int> cover) {
    return Isolate.run(() => syncAlbumCoverJpeg(cover));
  }

  Future<db.LocalSongsTableData?> _findByPath(String relativePath) =>
      (_database.select(
        _database.localSongsTable,
      )..where((t) => t.path.equals(relativePath))).getSingleOrNull();

  /// Resolves a collision-free relative path for [song]. Reuses [byServer]'s
  /// path or an untracked file at [basePath], while disambiguating when another
  /// downloaded song (or a tracked/user file) already occupies [basePath].
  Future<String> _resolveTargetPath(
    Song song,
    String basePath,
    db.LocalSongsTableData? byServer,
  ) async {
    var candidate = basePath;
    for (var attempt = 0; ; attempt++) {
      if (attempt > 0) {
        candidate = _disambiguatedPath(basePath, song.id, attempt);
      }
      final atPath = await _findByPath(candidate);
      if (atPath == null) {
        if (await _folder.fileAt(candidate) == null) {
          return candidate;
        }
        continue;
      }
      if (byServer != null && atPath.uuid == byServer.uuid) {
        return candidate;
      }
      if (byServer == null && atPath.serverSongId == null && attempt == 0) {
        return candidate;
      }
    }
  }

  String _disambiguatedPath(String basePath, String songId, int attempt) {
    final suffix = attempt == 1 ? '' : '-$attempt';
    final hash = sha256.convert(utf8.encode(songId)).toString().substring(0, 6);
    final dir = p.posix.dirname(basePath);
    final name = p.posix.basename(basePath);
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    final fileName = '$stem [$hash$suffix]$ext';
    return dir == '.' || dir.isEmpty ? fileName : '$dir/$fileName';
  }

  Future<void> _upsert(
    String uuid,
    Song song,
    String relativePath,
    SyncFolderFile written,
    String? extension, {
    ({bool hasCover, String? directory}) cover = (
      hasCover: false,
      directory: null,
    ),
  }) async {
    final year = song.releaseDate?.year ?? song.originalDate?.year;
    final albumArtist = song.artists.isEmpty
        ? song.displayArtist
        : song.artists.first.name;
    final coverId = cover.hasCover && cover.directory != null
        ? folderCoverIdFor(cover.directory!)
        : null;
    await _database.transaction(() async {
      final atPath = await _findByPath(relativePath);
      if (atPath != null &&
          atPath.uuid != uuid &&
          atPath.serverSongId == null) {
        await (_database.delete(
          _database.localSongsTable,
        )..where((t) => t.uuid.equals(atPath.uuid))).go();
      }
      await _database
          .into(_database.localSongsTable)
          .insertOnConflictUpdate(
            db.LocalSongsTableCompanion.insert(
              uuid: uuid,
              path: relativePath,
              contentUri: Value(
                _folder.storesContentUri ? written.location : null,
              ),
              serverSongId: Value(song.id),
              matchKey: Value(
                computeMatchKey(
                  artist: song.displayArtist,
                  album: song.album?.name,
                  title: song.title,
                  durationMs: song.duration?.inMilliseconds,
                ),
              ),
              title: Value(song.title),
              artist: Value(song.displayArtist),
              artists: Value(
                song.artists.map((artist) => artist.name).toList(),
              ),
              album: Value(song.album?.name),
              albumArtist: Value(albumArtist),
              discNumber: Value(song.discNr),
              trackNumber: Value(song.trackNr),
              year: Value(year),
              genre: Value(song.genres.isEmpty ? null : song.genres.first),
              durationMs: Value(song.duration?.inMilliseconds),
              codec: Value(_codecOf(relativePath, extension)),
              bitrate: Value(song.bitRate),
              sampleRate: Value(song.sampleRate),
              hasCover: Value(coverId != null),
              coverId: Value(coverId),
              state: const Value('indexed'),
              lastModified: written.lastModified,
              fileSize: Value(written.size),
              scannedAt: DateTime.now(),
            ),
          );
      // the album's other rows get the same bookkeeping in the same
      // transaction: a completed download shows its album art before the
      // next scan re-indexes them. Rows that already carry art (embedded,
      // from an earlier scan) keep their own cover id.
      final albumName = song.album?.name;
      if (coverId != null && albumName != null) {
        await (_database.update(
          _database.localSongsTable,
        )
              ..where(
                (t) =>
                    t.album.equals(albumName) &
                    t.albumArtist.equals(albumArtist) &
                    t.state.equals('indexed') &
                    t.hasCover.equals(false) &
                    t.uuid.equals(uuid).not(),
              ))
            .write(
              db.LocalSongsTableCompanion(
                hasCover: const Value(true),
                coverId: Value(coverId),
              ),
            );
      }
      // the download mapping is an exact link; it is written alongside the
      // serverSongId column so the link table stays the single linking surface
      final serverConfigId = scopeServerId(song.id);
      if (serverConfigId != null &&
          serverConfigId != AuthRepository.localServerId) {
        await SongLinkRepository(database: _database).linkExact(
          localUuid: uuid,
          serverConfigId: serverConfigId,
          serverSongId: scopeRawId(song.id),
        );
        // the folder this write landed in belongs to this server: record the
        // binding so a later sync matches the files instead of re-downloading
        final folderRoot = _folderRoot;
        if (folderRoot != null && folderRoot.isNotEmpty) {
          await FolderProvenanceRepository(database: _database).record(
            folderRoot,
            serverConfigId,
          );
        }
      }
    });
    // the synced row is indexed metadata, so the album / artist / genre
    // rollups recompute from it. Best-effort: a rollup hiccup must not fail
    // the sync — the next changed scan or mutation recomputes them.
    try {
      await LocalAggregateWriter(database: _database).rebuild();
    } catch (e, st) {
      Log.debug('sync writer: could not rebuild the aggregates', e: e, st: st);
    }
  }

  /// Writes the album directory's single `cover.jpg`, from the server cover of
  /// [song] or the embedded art of [source]. A cover this app never wrote is
  /// the user's own and is left alone; identical art is not rewritten.
  ///
  /// Returns whether the directory carries a usable cover after the call —
  /// written now, already written by an earlier sync, or the user's own — and
  /// its directory, so [_upsert] records the art on the row: a completed
  /// download shows its album art before the next scan.
  ///
  /// The ownership check and the write are one critical section per directory
  /// ([_withCoverLock]): two concurrent song syncs of one album would
  /// otherwise both see "no cover yet" and both create it, and the provider
  /// answers the second create with a collision-renamed `cover.jpg (1)`.
  Future<({bool hasCover, String? directory})> _writeAlbumCover(
    Song song,
    File source,
  ) async {
    final directory = syncDirectoryFor(song);
    final relativePath = '$directory/$syncAlbumCoverFileName';
    List<int>? bytes;
    if (song.coverId.isNotEmpty && _coverBytes != null) {
      try {
        bytes = await _coverBytes(song.coverId);
      } catch (_) {
        // a failed fetch falls through to the file's own art
      }
    }
    if (bytes == null || bytes.isEmpty) {
      try {
        // the embedded-art read parses the whole file and decodes the
        // picture payload: off the UI isolate when the default reader is
        // in use (a custom reader may capture closures), inline on web
        final sourcePath = source.path;
        bytes = kIsWeb || _tagReader is! AudioMetadataTagReader
            ? _tagReader.read(source).cover
            : await _readEmbeddedCoverBytes(sourcePath);
      } catch (_) {
        // an unreadable file has no art to add
      }
    }
    if (bytes == null || bytes.isEmpty) {
      // no art available: the directory may still carry the user's own cover
      final existing = await _folder.fileAt(relativePath);
      return (hasCover: existing != null, directory: directory);
    }
    // a final non-null binding: the closure below cannot rely on promotion
    final cover = bytes;
    final hash = sha256.convert(cover).toString();
    await _withCoverLock(directory, () async {
      final row = await (_database.select(
        _database.syncAlbumCoversTable,
      )..where((t) => t.directory.equals(directory))).getSingleOrNull();
      if (row != null && row.coverHash == hash) return;

      final existing = await _folder.fileAt(relativePath);
      // a cover without an ownership row is the user's own: never replace it
      if (existing != null && row == null) return;

      final temporary = File(
        '${source.path}.crossonic-cover-'
        '${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        // the JPEG decode/re-encode is the single biggest per-song finalize
        // cost: it runs off the UI isolate (web keeps it inline)
        final jpeg = kIsWeb
            ? syncAlbumCoverJpeg(cover)
            : await _reencodeCoverJpeg(cover);
        await temporary.writeAsBytes(jpeg);
        await _folder.writeFile(
          relativePath,
          temporary,
          existingLocation: existing?.location,
        );
      } finally {
        if (await temporary.exists()) {
          try {
            await temporary.delete();
          } catch (_) {}
        }
      }
      await _database
          .into(_database.syncAlbumCoversTable)
          .insertOnConflictUpdate(
            db.SyncAlbumCoversTableCompanion.insert(
              directory: directory,
              coverHash: hash,
              updatedAt: DateTime.now(),
            ),
          );
      Log.debug("wrote the album cover for '$directory'");
    });
    // every path through the lock leaves a usable cover.jpg in the directory:
    // written now, identical art already in place, or the user's own
    return (hasCover: true, directory: directory);
  }

  /// Cover writes for one album directory, serialized process-wide. Each
  /// caller waits for the previous holder to finish, so the ownership check
  /// and the write cannot interleave. Keyed by directory, not by writer
  /// instance: production creates one [SyncLibraryWriter] per finalized song,
  /// and the songs of one album share the directory.
  static final Map<String, Future<void>> _coverWriteLocks = {};

  static Future<void> _withCoverLock(
    String directory,
    Future<void> Function() body,
  ) {
    final previous = _coverWriteLocks[directory] ?? Future<void>.value();
    final current = Completer<void>();
    _coverWriteLocks[directory] = current.future;
    return previous.then((_) => body()).whenComplete(() {
      if (identical(_coverWriteLocks[directory], current.future)) {
        _coverWriteLocks.remove(directory);
      }
      current.complete();
    });
  }

  /// The container format of the written file: its extension without the dot.
  String? _codecOf(String relativePath, String? extension) {
    final candidate = extension ?? p.posix.extension(relativePath);
    final dot = candidate.lastIndexOf('.');
    final value = dot < 0 ? candidate : candidate.substring(dot + 1);
    return value.isEmpty ? null : value.toLowerCase();
  }
}

/// What one [SyncLibraryMigrator.migrate] pass changed.
class SyncMigrationReport {
  const SyncMigrationReport({
    this.migrated = 0,
    this.skipped = 0,
    this.failed = 0,
  });

  final int migrated;
  final int skipped;
  final int failed;
}

/// Moves files an older build stored flat under the folder root as
/// `<songId>` into the human-first layout, embedding tags and updating the
/// mapping on the way.
class SyncLibraryMigrator {
  SyncLibraryMigrator({
    required this._database,
    required this._folder,
    this._tagWriter = const EmbeddingMetadataWriter(),
    this.coverBytes,
    required this.resolveSong,
    this._folderRoot,
  });

  final db.Database _database;
  final SyncFolderTarget _folder;
  final MetadataWriter _tagWriter;
  final CoverBytesLoader? coverBytes;
  final Future<Song?> Function(String songId) resolveSong;

  /// The sync folder setting the migrated files live in, recorded as the
  /// folder's server provenance by the writer each migrated song goes through.
  final String? _folderRoot;

  /// Migrates the legacy files of [songIds].
  ///
  /// A song already mapped to a file that still exists is skipped; a legacy
  /// file whose metadata cannot be resolved is reported as failed and left in
  /// place, so a later pass can retry it rather than lose the bytes.
  Future<SyncMigrationReport> migrate(Iterable<String> songIds) async {
    final files = await _folder.listFiles();
    final byPath = <String, SyncFolderFile>{
      for (final file in files) file.relativePath: file,
    };
    final rootByName = <String, SyncFolderFile>{
      for (final file in files)
        if (!file.relativePath.contains('/')) file.relativePath: file,
    };
    final locations = {for (final file in files) file.location};
    final rows = await _database.select(_database.localSongsTable).get();
    final byServer = <String, db.LocalSongsTableData>{
      for (final row in rows)
        if (row.serverSongId != null) row.serverSongId!: row,
    };
    final idList = songIds.toList();
    final rawIdCount = <String, int>{};
    for (final id in idList) {
      final raw = scopeRawId(id);
      rawIdCount[raw] = (rawIdCount[raw] ?? 0) + 1;
    }
    final writer = SyncLibraryWriter(
      database: _database,
      folder: _folder,
      tagWriter: _tagWriter,
      coverBytes: coverBytes,
      folderRoot: _folderRoot,
    );

    var migrated = 0;
    var skipped = 0;
    var failed = 0;
    for (final id in idList) {
      final row = byServer[id];
      if (row != null &&
          (byPath.containsKey(row.path) ||
              (row.contentUri != null && locations.contains(row.contentUri)))) {
        skipped++;
        continue;
      }
      final encoded = safeFlatFilename(id);
      final raw = scopeRawId(id);
      final legacy =
          rootByName[encoded] ??
          rootByName[id] ??
          (id != raw && rawIdCount[raw] == 1 ? rootByName[raw] : null);
      if (legacy == null) {
        skipped++;
        continue;
      }
      final song = await resolveSong(id);
      if (song == null) {
        failed++;
        continue;
      }
      MaterializedSyncFile? materialized;
      try {
        materialized = await _folder.materialize(legacy.location);
        final extension = detectAudioExtension(materialized.file);
        await writer.writeSong(song, materialized.file, extension: extension);
        await _folder.delete(legacy.location);
        migrated++;
      } catch (e, st) {
        Log.debug("sync migration failed for song $id", e: e, st: st);
        failed++;
      } finally {
        if (materialized?.temporary ?? false) {
          try {
            await materialized!.file.delete();
          } catch (_) {}
        }
      }
    }
    final report = SyncMigrationReport(
      migrated: migrated,
      skipped: skipped,
      failed: failed,
    );
    Log.debug(
      "sync migration finished: migrated=${report.migrated} "
      "skipped=${report.skipped} failed=${report.failed}",
    );
    return report;
  }
}

/// What one [SyncLibraryCleanup.cleanup] pass removed.
class SyncCleanupReport {
  const SyncCleanupReport({this.deletedFiles = 0, this.deletedRows = 0});

  final int deletedFiles;
  final int deletedRows;
}

/// Keeps the sync folder and the mapping in step in both directions.
///
/// A row whose file vanished is dropped, so the sync pass re-fetches the song.
/// A file the app owns that has no row is deleted, while a file the user put
/// in the folder is left alone.
class SyncLibraryCleanup {
  SyncLibraryCleanup({
    required this._database,
    required this._folder,
    required this.resolveSong,
  });

  final db.Database _database;
  final SyncFolderTarget _folder;
  final Future<Song?> Function(String songId) resolveSong;

  Future<SyncCleanupReport> cleanup(Iterable<String> libraryIds) async {
    final files = await _folder.listFiles();
    final rows = await _database.select(_database.localSongsTable).get();
    final filesByPath = {for (final file in files) file.relativePath: file};
    final filesByUri = {for (final file in files) file.location: file};

    var deletedRows = 0;
    for (final row in rows) {
      final exists =
          filesByPath.containsKey(row.path) ||
          (row.contentUri != null && filesByUri.containsKey(row.contentUri));
      if (exists) continue;
      // the file was deleted outside the app: forget the mapping so the song
      // is fetched again instead of pointing at nothing
      await (_database.delete(
        _database.localSongsTable,
      )..where((t) => t.uuid.equals(row.uuid))).go();
      deletedRows++;
    }

    final rowsByPath = {for (final row in rows) row.path: row};
    final rowsByUri = <String, db.LocalSongsTableData>{
      for (final row in rows)
        if (row.contentUri != null) row.contentUri!: row,
    };
    final ids = libraryIds.toSet();
    final managedDirectories = <String>{};
    for (final id in ids) {
      final song = await resolveSong(id);
      if (song != null) managedDirectories.add(syncDirectoryFor(song));
    }

    var deletedFiles = 0;
    for (final file in files) {
      if (rowsByPath.containsKey(file.relativePath) ||
          rowsByUri.containsKey(file.location)) {
        continue;
      }
      final name = p.posix.basename(file.relativePath);
      final directory = p.posix.dirname(file.relativePath);
      final isRoot = directory == '.' || directory.isEmpty;
      // a flat, id-named file is the old build's own naming; an audio file in
      // a directory this app manages for a known album is one this app wrote.
      // Anything else may be the user's own file and is never touched.
      final legacy =
          isRoot &&
          !isLocalAudioFile(name) &&
          (ids.contains(songIdFromFlatFilename(name)) || ids.contains(name));
      final managedLayoutFile =
          isLocalAudioFile(name) && managedDirectories.contains(directory);
      if (!legacy && !managedLayoutFile) continue;
      await _folder.delete(file.location);
      deletedFiles++;
    }
    // deleted rows change the album / artist / genre rollups, so recompute
    // them — but only when a row actually went, so a cleanup that removed no
    // mapping writes nothing. Best-effort like the other rollup hooks.
    if (deletedRows > 0) {
      try {
        await LocalAggregateWriter(database: _database).rebuild();
      } catch (e, st) {
        Log.debug(
          'sync cleanup: could not rebuild the aggregates',
          e: e,
          st: st,
        );
      }
    }
    final report = SyncCleanupReport(
      deletedFiles: deletedFiles,
      deletedRows: deletedRows,
    );
    Log.debug(
      "sync cleanup finished: deletedFiles=${report.deletedFiles} "
      "deletedRows=${report.deletedRows}",
    );
    return report;
  }
}

/// The extension of the audio container [file] actually carries, read from
/// its first bytes. Legacy downloads were stored without a name or suffix, so
/// this is the only truthful source for the layout name.
String detectAudioExtension(File file) {
  final reader = file.openSync();
  try {
    final header = reader.readSync(12);
    if (header.length >= 4 &&
        header[0] == 0x66 &&
        header[1] == 0x4C &&
        header[2] == 0x61 &&
        header[3] == 0x43) {
      return '.flac';
    }
    if (header.length >= 4 &&
        header[0] == 0x4F &&
        header[1] == 0x67 &&
        header[2] == 0x67 &&
        header[3] == 0x53) {
      reader.setPositionSync(0);
      final head = reader.readSync(256);
      final marker = String.fromCharCodes(head);
      return marker.contains('OpusHead') ? '.opus' : '.ogg';
    }
    if (header.length >= 8 &&
        String.fromCharCodes(header.sublist(4, 8)) == 'ftyp') {
      return '.m4a';
    }
    return '.mp3';
  } finally {
    reader.closeSync();
  }
}
