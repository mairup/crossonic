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
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_aggregate_writer.dart';
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/uuid_v4.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/exceptions.dart';
import 'package:crossonic/data/services/opensubsonic/models/album_info_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/album_list2_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/album_versions_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/albumid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/appears_on_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artist_info2_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artistid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artists_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/genre_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/genres_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/indexid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/listenbrainz_config_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/lyrics_list_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/lyrics_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/music_folder_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/opensubsonic_extension_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/playlist_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/playlists_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/random_songs_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/scan_status_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/search_result3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_info.dart';
import 'package:crossonic/data/services/opensubsonic/models/songs_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/starred2_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/structured_lyrics_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/token_info_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart';

class LocalSubsonicService extends SubsonicService {
  final Database database;
  final LocalLibrarySource library;
  final KeyValueRepository? keyValue;
  LocalCoverReader? covers;

  LocalSubsonicService({
    required this.database,
    required this.library,
    this.keyValue,
  });

  static const _listenBrainzKey = "listenbrainz_local";

  late final KeyValueRepository _keyValues =
      keyValue ?? KeyValueRepository(database: database);

  /// Keeps the S1 aggregate rollups in step with the index and the favorites
  /// table: a star flips `local_album_aggregate.starred`/`starredAt` (and
  /// `local_artist_aggregate.starredAt`), and every structural mutation
  /// rebuilds the rollups (see [LocalAggregateWriter]). The read paths below
  /// serve from these rollups instead of re-grouping `local_songs` per call.
  late final LocalAggregateWriter _aggregates = LocalAggregateWriter(
    database: database,
  );

  /// The rollups are rebuilt once per service instance when the version
  /// marker is missing or stale — a database upgraded onto the aggregate
  /// columns, or one whose rollups predate them. Scan and mutation paths keep
  /// them current afterwards, so an upgrade never serves empty or NULL
  /// rollups and a fresh install pays for exactly one rebuild.
  Future<void>? _aggregatesBootstrap;

  Future<void> _ensureAggregates() =>
      _aggregatesBootstrap ??= _bootstrapAggregates();

  Future<void> _bootstrapAggregates() async {
    final version = await _keyValues.loadString(
      LocalAggregateWriter.aggregatesVersionKey,
    );
    if (version != database.schemaVersion.toString()) {
      await _aggregates.rebuild();
    }
  }

  /// The `AlbumID3Model` the read paths report, built from an aggregate row:
  /// every field the Dart regrouping used to compute per call — the summed
  /// per-track rounded duration, the oldest scannedAt, the top genre, the
  /// star date, the artist sort key — is a column here. [song] carries the
  /// album's tracks for the album-detail path; the list paths leave it null.
  AlbumID3Model _albumModelFromAggregate(
    LocalAlbumAggregateTableData row, {
    List<ChildModel>? song,
  }) {
    final albumArtist = row.albumArtistName;
    return AlbumID3Model(
      id: row.albumId,
      name: row.name,
      version: null,
      artist: albumArtist.isEmpty ? null : albumArtist,
      artistId: row.albumArtistId,
      coverArt: row.coverId,
      songCount: row.songCount,
      duration: row.durationSeconds ?? 0,
      playCount: null,
      created: row.oldestAddedAt ?? row.newestAddedAt,
      starred: row.starredAt,
      year: row.year,
      genre: row.topGenre,
      played: null,
      userRating: null,
      averageRating: null,
      recordLabels: null,
      musicBrainzId: null,
      releaseMbid: null,
      genres: null,
      artists: null,
      displayArtist: albumArtist.isEmpty ? null : albumArtist,
      releaseTypes: null,
      moods: null,
      sortName: null,
      originalReleaseDate: null,
      releaseDate: null,
      isCompilation: null,
      explicitStatus: null,
      discTitles: null,
      song: song,
    );
  }

  /// The `ArtistID3Model` for an aggregate artist row and its owned albums
  /// (already sorted by name). The artist cover is the first owned album's
  /// cover, matching the album list the artist page shows.
  ArtistID3Model _artistModelFromAggregate(
    LocalArtistAggregateTableData artist,
    List<AlbumID3Model> ownedAlbums,
  ) {
    return ArtistID3Model(
      id: artist.artistId,
      name: artist.name,
      coverArt: ownedAlbums.isEmpty ? null : ownedAlbums.first.coverArt,
      artistImageUrl: null,
      albumCount: ownedAlbums.length,
      starred: artist.starredAt,
      musicBrainzId: null,
      sortName: null,
      roles: null,
      userRating: null,
      averageRating: null,
      album: ownedAlbums,
    );
  }

  /// Orders an artist's owned albums the way the old per-call regrouping did:
  /// by lowercased album name, then the raw name, then the album id as a
  /// deterministic tie-break.
  int _compareOwnedAlbums(
    LocalAlbumAggregateTableData a,
    LocalAlbumAggregateTableData b,
  ) {
    final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    if (byName != 0) return byName;
    final raw = a.name.compareTo(b.name);
    if (raw != 0) return raw;
    return a.albumId.compareTo(b.albumId);
  }

  String _localScopedId(String id) => "local:${scopeRawId(id)}";

  Future<PlaylistTableData?> _playlistRow(String id) => (database.select(
    database.playlistTable,
  )..where((t) => t.id.equals(_localScopedId(id)))).getSingleOrNull();

  PlaylistModel _playlistModel(
    PlaylistTableData row, {
    List<ChildModel>? entry,
  }) => PlaylistModel(
    id: scopeRawId(row.id),
    name: row.name,
    comment: row.comment,
    owner: "local",
    public: true,
    songCount: row.songCount,
    duration: (row.durationMs / 1000).round(),
    created: row.created,
    changed: row.changed,
    coverArt: row.coverArt == null ? null : scopeRawId(row.coverArt!),
    allowedUser: null,
    entry: entry,
  );

  String _replaceExtension(String path, String extension) {
    final slash = path.lastIndexOf("/");
    final backslash = path.lastIndexOf("\\");
    final separator = slash > backslash ? slash : backslash;
    final dot = path.lastIndexOf(".");
    if (dot <= separator) return "$path$extension";
    return "${path.substring(0, dot)}$extension";
  }

  Future<String?> _lyricsText(LocalSongsTableData row) async {
    final source = treeSourceFor(library.folder);
    if (source == null) return null;
    final contentUri = row.contentUri;
    final entry = LocalTreeEntry(
      relativePath: _replaceExtension(row.path, ".lrc"),
      documentUri: contentUri == null || contentUri.isEmpty
          ? null
          : _replaceExtension(contentUri, ".lrc"),
      lastModified: row.lastModified,
      size: 0,
      isTemporary: contentUri != null && contentUri.isNotEmpty,
    );
    File? file;
    try {
      file = await source.materialize(entry);
      if (!await file.exists()) return null;
      return await file.readAsString();
    } on Object {
      return null;
    } finally {
      if (entry.isTemporary && file != null) {
        try {
          await file.delete();
        } on Object catch (_) {}
      }
    }
  }

  List<StructuredLyricsLine> _parseLyrics(String value) {
    final rawLines = value.split("\n");
    while (rawLines.isNotEmpty && rawLines.last.trim().isEmpty) {
      rawLines.removeLast();
    }
    final timestampPattern = RegExp(r"^\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]");
    final offsetPattern = RegExp(
      r"^\[offset:\s*([+-]?\d+)\s*\]$",
      caseSensitive: false,
    );
    final metadataPattern = RegExp(r"^\[[a-zA-Z][a-zA-Z0-9_-]*:[^\]]*\]$");

    var offsetMs = 0.0;
    final parsed = <StructuredLyricsLine>[];

    for (final raw in rawLines) {
      final text = raw.endsWith("\r") ? raw.substring(0, raw.length - 1) : raw;
      final trimmed = text.trim();

      final offsetMatch = offsetPattern.firstMatch(trimmed);
      if (offsetMatch != null) {
        offsetMs = double.parse(offsetMatch.group(1)!);
        continue;
      }

      final starts = <double>[];
      var remaining = text;
      while (true) {
        final match = timestampPattern.firstMatch(remaining);
        if (match == null) break;
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final fraction = match.group(3);
        final millis = fraction == null
            ? 0
            : int.parse(fraction.padRight(3, "0").substring(0, 3));
        starts.add(((minutes * 60 + seconds) * 1000 + millis).toDouble());
        remaining = remaining.substring(match.end);
      }

      if (starts.isEmpty) {
        if (metadataPattern.hasMatch(trimmed)) continue;
        parsed.add((value: text, start: null));
      } else {
        for (final start in starts) {
          parsed.add((value: remaining.trimLeft(), start: start));
        }
      }
    }

    final adjusted = parsed.map((line) {
      final start = line.start;
      if (start == null) return line;
      final shifted = start - offsetMs;
      return (value: line.value, start: shifted < 0 ? 0.0 : shifted);
    }).toList();

    if (adjusted.any((line) => line.start != null)) {
      final indexed = adjusted.asMap().entries.toList()
        ..sort((a, b) {
          final cmp = _compareNullable(a.value.start, b.value.start);
          return cmp != 0 ? cmp : a.key.compareTo(b.key);
        });
      return [for (final entry in indexed) entry.value];
    }
    return adjusted;
  }

  Future<ScanStatusModel> _scanStatus({bool? fullScan}) async {
    final songsTable = database.localSongsTable;
    // The scan status is an aggregate — a COUNT and the newest scanned_at —
    // answered by queries, never a full-table load.
    final countRow = await database
        .customSelect(
          'SELECT COUNT(*) AS song_count FROM local_songs WHERE state = ?',
          variables: [Variable.withString('indexed')],
          readsFrom: {songsTable},
        )
        .getSingle();
    final lastRow = await (database.select(songsTable)
          ..where((t) => t.state.equals("indexed"))
          ..orderBy([(t) => OrderingTerm.desc(t.scannedAt)])
          ..limit(1))
        .getSingleOrNull();
    return ScanStatusModel(
      scanning: library.scanning,
      count: countRow.read<int>('song_count'),
      lastScan: lastRow?.scannedAt,
      startTime: library.scanning ? library.scanStart : null,
      fullScan: fullScan,
      scanType: "local",
    );
  }

  Future<bool> _disableForeignKeys() async {
    final row = await database.customSelect("PRAGMA foreign_keys").getSingle();
    final enabled = row.data.values.first == 1;
    if (enabled) {
      await database.customStatement("PRAGMA foreign_keys = OFF");
    }
    return enabled;
  }

  Future<void> _restoreForeignKeys(bool enabled) async {
    if (enabled) {
      await database.customStatement("PRAGMA foreign_keys = ON");
    }
  }

  Future<Map<String, int?>> _durationsFor(Iterable<String> songIds) async {
    final rawIds = songIds.map(scopeRawId).toSet();
    if (rawIds.isEmpty) return const {};
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.uuid.isIn(rawIds) & t.state.equals("indexed"))).get();
    return {for (final row in rows) row.uuid: row.durationMs};
  }

  int _playlistDurationMs(
    Iterable<String> songIds,
    Map<String, int?> durations,
  ) {
    var duration = 0;
    for (final id in songIds) {
      duration += durations[scopeRawId(id)] ?? 0;
    }
    return duration;
  }

  Future<void> _syncPlaylistTotals(String rowId) async {
    final songs = await (database.select(
      database.playlistSongTable,
    )..where((t) => t.playlistId.equals(rowId))).get();
    final durations = await _durationsFor(songs.map((song) => song.songId));
    final duration = _playlistDurationMs(
      songs.map((song) => song.songId),
      durations,
    );
    await database.managers.playlistTable
        .filter((f) => f.id(rowId))
        .update(
          (o) => o(songCount: Value(songs.length), durationMs: Value(duration)),
        );
  }

  Future<LocalSongsTableData?> _row(String rawId) async {
    final uuid = scopeRawId(rawId);
    return (database.select(database.localSongsTable)
          ..where((t) => t.uuid.equals(uuid) & t.state.equals("indexed")))
        .getSingleOrNull();
  }

  String _albumArtistOf(LocalSongsTableData row) =>
      row.albumArtist ?? row.artist ?? "";

  String? _albumIdOf(LocalSongsTableData row) {
    final album = row.album;
    if (album == null) return null;
    return localAlbumId(album, _albumArtistOf(row));
  }

  String? _contentTypeFor(String? codec) {
    switch (codec?.trim().toLowerCase().replaceFirst(".", "")) {
      case "mp3":
        return "audio/mpeg";
      case "ogg":
        return "audio/ogg";
      case "opus":
        return "audio/opus";
      case "flac":
        return "audio/flac";
      case "m4a":
      case "mp4":
        return "audio/mp4";
      default:
        return null;
    }
  }

  ChildModel _child(LocalSongsTableData row, {DateTime? starred}) {
    final albumArtist = _albumArtistOf(row);
    final albumId = _albumIdOf(row);
    final artist = row.artist;
    return ChildModel(
      id: row.uuid,
      parent: albumId,
      isDir: false,
      title: row.title ?? "",
      album: row.album,
      artist: artist,
      track: row.trackNumber,
      year: row.year,
      genre: row.genre,
      coverArt: row.hasCover ? (row.coverId ?? row.uuid) : null,
      size: row.fileSize,
      contentType: _contentTypeFor(row.codec),
      suffix: row.codec,
      transcodedContentType: null,
      transcodedSuffix: null,
      duration: row.durationMs == null ? null : (row.durationMs! + 500) ~/ 1000,
      bitRate: row.bitrate,
      bitDepth: null,
      samplingRate: row.sampleRate,
      channelCount: null,
      path: row.path,
      isVideo: null,
      userRating: null,
      averageRating: null,
      playCount: null,
      discNumber: row.discNumber,
      created: row.lastModified,
      starred: starred,
      albumId: albumId,
      artistId: artist == null || artist.isEmpty ? null : localArtistId(artist),
      type: "music",
      mediaType: "song",
      bookmarkPosition: null,
      originalWidth: null,
      originalHeight: null,
      played: null,
      bpm: null,
      comment: null,
      sortName: null,
      musicBrainzId: null,
      genres: row.genre == null ? null : [(name: row.genre!)],
      artists: row.artists
          .where((name) => name.isNotEmpty)
          .map((name) => (id: localArtistId(name), name: name))
          .toList(),
      displayArtist: artist,
      albumArtists: albumArtist.isEmpty
          ? null
          : [(id: localArtistId(albumArtist), name: albumArtist)],
      displayAlbumArtist: row.albumArtist,
      contributors: null,
      displayComposer: null,
      moods: null,
      replayGain: null,
      explicitStatus: null,
      originalReleaseDate: null,
      releaseDate: null,
    );
  }

  List<ChildModel> _children(
    Iterable<LocalSongsTableData> rows, {
    Map<String, DateTime> starredSongs = const {},
  }) => [for (final row in rows) _child(row, starred: starredSongs[row.uuid])];

  int _compareNullable<T extends Comparable<Object>>(
    T? a,
    T? b, {
    bool desc = false,
  }) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    final result = a.compareTo(b);
    return desc ? -result : result;
  }

  int _compareTracks(LocalSongsTableData a, LocalSongsTableData b) {
    final disc = _compareNullable(a.discNumber, b.discNumber);
    if (disc != 0) return disc;
    final track = _compareNullable(a.trackNumber, b.trackNumber);
    if (track != 0) return track;
    return (a.title ?? "").compareTo(b.title ?? "");
  }

  Future<Map<String, DateTime>> _favoritesOfType(String type) async {
    final rows = await (database.select(
      database.favoritesTable,
    )..where((t) => t.type.equals(type))).get();
    return {
      for (final row in rows)
        if (row.id.startsWith("local:")) scopeRawId(row.id): row.starred,
    };
  }

  String _indexKey(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return "#";
    final first = trimmed.substring(0, 1).toUpperCase();
    return RegExp(r"[A-Z]").hasMatch(first) ? first : "#";
  }

  int _compareIndexKeys(String a, String b) {
    if (a == b) return 0;
    if (a == "#") return 1;
    if (b == "#") return -1;
    return a.compareTo(b);
  }

  int _compareNames(String a, String b) {
    final result = a.toLowerCase().compareTo(b.toLowerCase());
    return result == 0 ? a.compareTo(b) : result;
  }

  @override
  Future<Result<void>> updatePlaylist(
    Connection con,
    String playlistId, {
    String? name,
    String? comment,
    Iterable<String> songIdToAdd = const [],
    Iterable<int> songIndexToRemove = const [],
  }) async {
    final row = await _playlistRow(playlistId);
    if (row == null) {
      return Result.error(
        SubsonicException(
          SubsonicErrorCode.notFound,
          "Unknown playlist: $playlistId",
        ),
      );
    }
    final rowId = row.id;
    final now = DateTime.now();
    await database.managers.playlistTable
        .filter((f) => f.id(rowId))
        .update(
          (o) => o(
            name: Value.absentIfNull(name),
            comment: Value.absentIfNull(comment),
            changed: Value(now),
          ),
        );

    final removals = songIndexToRemove.toSet().toList()
      ..sort((a, b) => b.compareTo(a));
    for (final index in removals) {
      await (database.delete(
        database.playlistSongTable,
      )..where((t) => t.playlistId.equals(rowId) & t.index.equals(index))).go();
      await database.customUpdate(
        'UPDATE playlist_song SET "index" = "index" - 1 WHERE playlist_id = ? AND "index" > ?',
        variables: [Variable.withString(rowId), Variable.withInt(index)],
        updates: {database.playlistSongTable},
      );
    }

    final additions = songIdToAdd.toList();
    if (additions.isNotEmpty) {
      final last =
          await (database.select(database.playlistSongTable)
                ..where((t) => t.playlistId.equals(rowId))
                ..orderBy([(t) => OrderingTerm.desc(t.index)])
                ..limit(1))
              .getSingleOrNull();
      final start = (last?.index ?? -1) + 1;
      final foreignKeys = await _disableForeignKeys();
      try {
        await database.managers.playlistSongTable.bulkCreate(
          (o) => additions.asMap().entries.map(
            (entry) => o(
              playlistId: rowId,
              index: start + entry.key,
              songId: _localScopedId(entry.value),
            ),
          ),
        );
      } finally {
        await _restoreForeignKeys(foreignKeys);
      }
    }

    await _syncPlaylistTotals(rowId);
    return const Result.ok(null);
  }

  @override
  Future<Result<void>> setPlaylistCover(
    Connection con,
    String id,
    String mime,
    Uint8List cover,
  ) async {
    final row = await _playlistRow(id);
    if (row == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown playlist: $id"),
      );
    }
    final coverId = _localScopedId(id);
    // the cover sink is the library's: the scanner writes embedded covers
    // through the same store, so playlist covers land in one place
    final store = library.coverStore;
    if (store != null) {
      await store.putCover(coverId, cover);
    }
    await database.managers.playlistTable
        .filter((f) => f.id(row.id))
        .update((o) => o(coverArt: Value(coverId)));
    return const Result.ok(null);
  }

  @override
  Future<Result<PlaylistsModel>> getPlaylists(Connection con) async {
    final rows =
        await (database.select(database.playlistTable)
              ..where((t) => t.id.like("local:%"))
              ..orderBy([(t) => OrderingTerm.desc(t.created)]))
            .get();
    return Result.ok(
      PlaylistsModel(playlist: rows.map(_playlistModel).toList()),
    );
  }

  @override
  Future<Result<PlaylistModel>> getPlaylist(Connection con, String id) async {
    final row = await _playlistRow(id);
    if (row == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown playlist: $id"),
      );
    }
    final songs =
        await (database.select(database.playlistSongTable)
              ..where((t) => t.playlistId.equals(row.id))
              ..orderBy([(t) => OrderingTerm.asc(t.index)]))
            .get();
    final rawIds = songs.map((song) => scopeRawId(song.songId)).toSet();
    final indexed = rawIds.isEmpty
        ? const <LocalSongsTableData>[]
        : await (database.select(database.localSongsTable)
                ..where((t) => t.uuid.isIn(rawIds) & t.state.equals("indexed")))
              .get();
    final starredSongs = await _favoritesOfType("song");
    final byId = {for (final song in indexed) song.uuid: song};
    final entries = <ChildModel>[];
    for (final song in songs) {
      final indexedSong = byId[scopeRawId(song.songId)];
      if (indexedSong != null) {
        entries.add(
          _child(indexedSong, starred: starredSongs[indexedSong.uuid]),
        );
      }
    }
    return Result.ok(_playlistModel(row, entry: entries));
  }

  @override
  Future<Result<void>> deletePlaylist(Connection con, String id) async {
    final row = await _playlistRow(id);
    if (row == null) return const Result.ok(null);
    await (database.delete(
      database.playlistSongTable,
    )..where((t) => t.playlistId.equals(row.id))).go();
    await (database.delete(
      database.playlistTable,
    )..where((t) => t.id.equals(row.id))).go();
    return const Result.ok(null);
  }

  @override
  Future<Result<PlaylistModel?>> createPlaylist(
    Connection con, {
    String? playlistId,
    String? playlistName,
    Iterable<String> songIds = const [],
  }) async {
    final rawId = playlistId == null ? uuidV4() : scopeRawId(playlistId);
    final rowId = _localScopedId(rawId);
    final songs = songIds.toList();
    final durations = await _durationsFor(songs);
    final totalDurationMs = _playlistDurationMs(songs, durations);
    final now = DateTime.now();
    // PRAGMA foreign_keys must be toggled outside any transaction in SQLite.
    final foreignKeys = songs.isNotEmpty ? await _disableForeignKeys() : false;
    try {
      await database.transaction(() async {
        final existing = await _playlistRow(rawId);
        if (existing != null) {
          await database.managers.playlistTable
              .filter((f) => f.id(rowId))
              .update(
                (o) => o(
                  name: Value.absentIfNull(playlistName),
                  songCount: Value(songs.length),
                  durationMs: Value(totalDurationMs),
                  changed: Value(now),
                ),
              );
          await (database.delete(
            database.playlistSongTable,
          )..where((t) => t.playlistId.equals(rowId))).go();
        } else {
          await database
              .into(database.playlistTable)
              .insert(
                PlaylistTableCompanion.insert(
                  id: rowId,
                  name: playlistName ?? "Playlist",
                  songCount: songs.length,
                  durationMs: totalDurationMs,
                  created: now,
                  changed: now,
                ),
              );
        }
        if (songs.isNotEmpty) {
          await database.managers.playlistSongTable.bulkCreate(
            (o) => songs.asMap().entries.map(
              (entry) => o(
                playlistId: rowId,
                index: entry.key,
                songId: _localScopedId(entry.value),
              ),
            ),
          );
        }
      });
    } finally {
      await _restoreForeignKeys(foreignKeys);
    }
    final row = await _playlistRow(rawId);
    return Result.ok(row == null ? null : _playlistModel(row));
  }

  @override
  Future<Result<ChildModel>> getSong(Connection con, String id) async {
    final row = await _row(id);
    if (row == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown song: $id"),
      );
    }
    final starredSongs = await _favoritesOfType("song");
    return Result.ok(_child(row, starred: starredSongs[row.uuid]));
  }

  String _seededKey(String seed, String id) =>
      sha256.convert(utf8.encode("$seed$id")).toString();

  List<T> _page<T>(List<T> items, int size, int offset) {
    final safeOffset = offset < 0 ? 0 : offset;
    final safeSize = size < 0 ? 0 : size;
    if (safeSize == 0 || safeOffset >= items.length) return const [];
    final end = safeOffset + safeSize;
    return items.sublist(safeOffset, end > items.length ? items.length : end);
  }

  @override
  Future<Result<SongsModel>> getSongs(
    Connection con, {
    String? search,
    bool starred = false,
    int? minBpm,
    int? maxBpm,
    int? fromYear,
    int? toYear,
    List<String> genres = const [],
    List<String> artistIds = const [],
    List<String> albumIds = const [],
    SongsSortMode? orderBy,
    bool orderDesc = false,
    String? seed,
    int? count,
    int? offset,
    List<int> musicFolderIds = const [],
  }) async {
    if (minBpm != null || maxBpm != null) {
      return Result.ok(SongsModel(song: const []));
    }
    await _ensureAggregates();
    // Paging clamps mirror the old `_page`: a negative size is an empty page,
    // a negative offset starts at the first row.
    final rawCount = count ?? 10;
    final rawOffset = offset ?? 0;
    final pageSize = rawCount < 0 ? 0 : rawCount;
    final pageOffset = rawOffset < 0 ? 0 : rawOffset;
    if (pageSize == 0) {
      return Result.ok(SongsModel(song: const []));
    }
    final starredSongs = await _favoritesOfType("song");
    final genreSet = genres.map(normalize).toSet();
    final artistIdSet = artistIds.map(scopeRawId).toSet();
    final albumIdSet = albumIds.map(scopeRawId).toSet();
    final query = search?.trim().toLowerCase();
    final seedValue = seed ?? "crossonic";

    // Every filter folds into one parameterised WHERE over the index, so a
    // call reads its page's rows — never the whole table. The id-shaped
    // filters (artistIds, albumIds) and the genre filter resolve through the
    // rollups first: their keys are Dart-side hashes / Unicode-aware
    // normalisations no SQL expression reproduces — the same resolution
    // getSongsByGenre and the byGenre album sort use.
    final songsTable = database.localSongsTable;
    final where = <String>["state = ?"];
    final variables = <Variable>[Variable.withString("indexed")];

    // search: the old code lowercased title/artist/album (without trimming)
    // and tested `contains(query)`; instr(lower(col), ?) > 0 is the same
    // substring test, and a NULL column matches nothing, as before.
    if (query != null && query.isNotEmpty) {
      where.add(
        "(instr(lower(title), ?) > 0 OR instr(lower(artist), ?) > 0"
        " OR instr(lower(album), ?) > 0)",
      );
      variables.addAll([
        Variable.withString(query),
        Variable.withString(query),
        Variable.withString(query),
      ]);
    }

    // starred: the favorites rows the old map keyed on — `local:` + uuid,
    // type song — as an EXISTS, so pending/failed rows still drop out.
    if (starred) {
      where.add(
        "EXISTS(SELECT 1 FROM favorites fv"
        " WHERE fv.type = 'song' AND fv.id = 'local:' || local_songs.uuid)",
      );
    }

    if (fromYear != null) {
      where.add("year >= ?");
      variables.add(Variable.withInt(fromYear));
    }
    if (toYear != null) {
      where.add("year <= ?");
      variables.add(Variable.withInt(toYear));
    }

    if (genreSet.isNotEmpty) {
      // Resolve the query genres to the exact genre values they match
      // (trim/case-insensitive, Unicode-aware) through the small genre
      // rollup, then match them with a parameterised IN.
      final genreRows = await database.select(
        database.localGenreAggregateTable,
      ).get();
      final matches = genreRows
          .map((row) => row.genre)
          .where((value) => genreSet.contains(normalize(value)))
          .toSet();
      if (matches.isEmpty) {
        return Result.ok(SongsModel(song: const []));
      }
      where.add("genre IN (${_sqlPlaceholders(matches.length)})");
      variables.addAll(matches.map(Variable.withString));
    }

    if (artistIdSet.isNotEmpty) {
      // The requested ids are hashes of normalised names; the artist rollup
      // maps them back to display names. The old filter matched the `artist`
      // column and the credited `artists` list — never the album artist — by
      // hashing every name; the same set, matched on the normalised name.
      final artistRows = await (database.select(
        database.localArtistAggregateTable,
      )..where((t) => t.artistId.isIn(artistIdSet.toList()))).get();
      if (artistRows.isEmpty) {
        return Result.ok(SongsModel(song: const []));
      }
      final names = artistRows.map((row) => row.name).toList();
      // Both sides go through lower(trim(?)): the rollup name is raw, the
      // column is normalised in SQL — the same shape getAppearsOn uses.
      final placeholders = List.filled(names.length, "lower(trim(?))").join(", ");
      where.add(
        "(lower(trim(artist)) IN ($placeholders)"
        " OR EXISTS(SELECT 1 FROM json_each(artists) je"
        " WHERE lower(trim(je.value)) IN ($placeholders)))",
      );
      variables.addAll(names.map(Variable.withString));
      variables.addAll(names.map(Variable.withString));
    }

    if (albumIdSet.isNotEmpty) {
      // Album ids hash the normalised (album, album-artist) pair; the album
      // rollup maps them back to the pair. Rows match on the same pair the
      // old `_albumIdOf` keyed on — album non-null, the effective album
      // artist `COALESCE(album_artist, artist, '')`.
      final albumRows = await (database.select(
        database.localAlbumAggregateTable,
      )..where((t) => t.albumId.isIn(albumIdSet.toList()))).get();
      if (albumRows.isEmpty) {
        return Result.ok(SongsModel(song: const []));
      }
      final pairs = <String>[];
      for (final row in albumRows) {
        pairs.add(
          "(album IS NOT NULL AND lower(trim(album)) = lower(trim(?))"
          " AND lower(trim(COALESCE(album_artist, artist, ''))) = lower(trim(?)))",
        );
        variables
          ..add(Variable.withString(row.name))
          ..add(Variable.withString(row.albumArtistName));
      }
      where.add("(${pairs.join(" OR ")})");
    }

    final whereSql = where.join(" AND ");

    // The seeded random draw hashes the caller seed into the order, which no
    // index can serve: read the matching ids, draw the page in Dart — the
    // same deterministic draw as before — and fetch just that page's rows,
    // the shape getRandomSongs already uses.
    if (orderBy == SongsSortMode.random) {
      final idRows = await database
          .customSelect(
            "SELECT uuid FROM local_songs WHERE $whereSql",
            variables: variables,
            readsFrom: {songsTable},
          )
          .get();
      final uuids = idRows.map((row) => row.read<String>("uuid")).toList();
      uuids.sort((a, b) {
        final result = _seededKey(seedValue, a).compareTo(
          _seededKey(seedValue, b),
        );
        if (result != 0) return orderDesc ? -result : result;
        return a.compareTo(b);
      });
      final paged = _page(uuids, rawCount, rawOffset);
      if (paged.isEmpty) {
        return Result.ok(SongsModel(song: const []));
      }
      final songs = _children(
        await _rowsForUuids(paged),
        starredSongs: starredSongs,
      );
      return Result.ok(SongsModel(song: songs));
    }

    // Every other sort is one ORDER BY + LIMIT/OFFSET query returning just
    // the page's ids, then the page's rows. The ORDER BY clauses reproduce
    // the old Dart comparators exactly, tie-breaks included: `uuid`
    // ascending is the old final tie-break, and the release/starred sorts
    // keep their null keys last in both directions.
    final needsStarredJoin = orderBy == SongsSortMode.starred;
    final from = needsStarredJoin
        ? "FROM local_songs LEFT JOIN favorites sf"
            " ON sf.type = 'song' AND sf.id = 'local:' || local_songs.uuid"
        : "FROM local_songs";
    final direction = orderDesc ? "DESC" : "ASC";
    final orderBySql = switch (orderBy) {
      SongsSortMode.release =>
        "ORDER BY CASE WHEN year > 0 THEN 0 ELSE 1 END,"
            " CASE WHEN year > 0 THEN year END $direction,"
            " uuid",
      SongsSortMode.added => "ORDER BY scanned_at $direction, uuid",
      SongsSortMode.starred =>
        "ORDER BY sf.starred IS NULL, sf.starred $direction, uuid",
      _ =>
        "ORDER BY lower(COALESCE(title, '')) $direction,"
            " COALESCE(title, '') $direction, uuid",
    };
    final idRows = await database
        .customSelect(
          "SELECT uuid $from WHERE $whereSql"
          " $orderBySql LIMIT ? OFFSET ?",
          variables: [
            ...variables,
            Variable.withInt(pageSize),
            Variable.withInt(pageOffset),
          ],
          readsFrom: needsStarredJoin
              ? {songsTable, database.favoritesTable}
              : {songsTable},
        )
        .get();
    final uuids = idRows.map((row) => row.read<String>("uuid")).toList();
    if (uuids.isEmpty) {
      return Result.ok(SongsModel(song: const []));
    }
    final songs = _children(
      await _rowsForUuids(uuids),
      starredSongs: starredSongs,
    );
    return Result.ok(SongsModel(song: songs));
  }

  /// The indexed rows for [uuids], in that order — a page's rows after an
  /// id-level query, never a full-table load.
  Future<List<LocalSongsTableData>> _rowsForUuids(List<String> uuids) async {
    if (uuids.isEmpty) return const [];
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.state.equals("indexed") & t.uuid.isIn(uuids))).get();
    final byUuid = {for (final row in rows) row.uuid: row};
    return [for (final uuid in uuids) byUuid[uuid]!];
  }

  /// `?` placeholders for an IN list of [count] values.
  String _sqlPlaceholders(int count) => List.filled(count, "?").join(", ");

  @override
  Future<Result<SongsModel>> getSongsByGenre(
    Connection con,
    String genre, {
    int? count,
    int? offset,
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    final starredSongs = await _favoritesOfType("song");
    final target = normalize(genre);
    // Resolve the genre to the exact genre values it matches (trim/case-
    // insensitive, Unicode-aware) through the small genre rollup, then page
    // the indexed genre column with a parameterised IN — never the whole
    // table.
    final genreRows = await database.select(
      database.localGenreAggregateTable,
    ).get();
    final matches = genreRows
        .map((row) => row.genre)
        .where((value) => normalize(value) == target)
        .toSet();
    if (matches.isEmpty) {
      return Result.ok(SongsModel(song: const []));
    }
    final rawCount = count ?? 10;
    final rawOffset = offset ?? 0;
    final rows = await (database.select(
      database.localSongsTable,
    )
          ..where((t) => t.state.equals("indexed") & t.genre.isIn(matches))
          ..orderBy([
            (t) => OrderingTerm.asc(const CustomExpression('lower(title)')),
            (t) => OrderingTerm.asc(t.title),
            (t) => OrderingTerm.asc(const CustomExpression('rowid')),
          ])
          ..limit(rawCount < 0 ? 0 : rawCount, offset: rawOffset < 0 ? 0 : rawOffset))
        .get();
    final songs = _children(rows, starredSongs: starredSongs);
    return Result.ok(SongsModel(song: songs));
  }

  @override
  Future<Result<LyricsModel>> getLyrics(
    Connection con,
    String artist,
    String title,
  ) async {
    // The old code scanned every indexed row for the first artist+title match;
    // a targeted query finds it. lower(trim(COALESCE(col, ''))) reproduces the
    // old normalize(value) for the ASCII names lyrics are looked up by, and
    // ORDER BY rowid keeps the old first-match semantics.
    final songsTable = database.localSongsTable;
    final matches =
        await database
            .customSelect(
              "SELECT uuid FROM local_songs WHERE state = ?"
              " AND lower(trim(COALESCE(artist, ''))) = lower(trim(?))"
              " AND lower(trim(COALESCE(title, ''))) = lower(trim(?))"
              " ORDER BY rowid LIMIT 1",
              variables: [
                Variable.withString("indexed"),
                Variable.withString(artist),
                Variable.withString(title),
              ],
              readsFrom: {songsTable},
            )
            .get();
    if (matches.isEmpty) {
      return Result.error(
        SubsonicException(
          SubsonicErrorCode.notFound,
          "No lyrics for $artist - $title",
        ),
      );
    }
    final row = await (database.select(songsTable)
          ..where(
            (t) =>
                t.uuid.equals(matches.first.read<String>('uuid')) &
                t.state.equals("indexed"),
          ))
        .getSingleOrNull();
    if (row == null) {
      return Result.error(
        SubsonicException(
          SubsonicErrorCode.notFound,
          "No lyrics for $artist - $title",
        ),
      );
    }
    final text = await _lyricsText(row);
    if (text == null) {
      return Result.error(
        SubsonicException(
          SubsonicErrorCode.notFound,
          "No lyrics for $artist - $title",
        ),
      );
    }
    return Result.ok(LyricsModel(value: text, artist: artist, title: title));
  }

  @override
  Future<Result<LyricsListModel>> getLyricsBySongId(
    Connection con,
    String id,
  ) async {
    final row = await _row(id);
    final text = row == null ? null : await _lyricsText(row);
    if (row == null || text == null) {
      return Result.ok(LyricsListModel(structuredLyrics: const []));
    }
    final lines = _parseLyrics(text);
    return Result.ok(
      LyricsListModel(
        structuredLyrics: [
          StructuredLyricsModel(
            lang: "zxx",
            synced: lines.any((line) => line.start != null),
            line: lines,
            displayArtist: row.artist,
            displayTitle: row.title,
            offset: null,
          ),
        ],
      ),
    );
  }

  @override
  Future<Result<GenresModel>> getGenres(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    // The genre rollup already carries the per-genre song/album counts the
    // old per-call regrouping computed from the whole index; only the
    // lowercased display order is applied here (genres are unique).
    final rows = await database.select(
      database.localGenreAggregateTable,
    ).get();
    rows.sort(
      (a, b) => a.genre.toLowerCase().compareTo(b.genre.toLowerCase()),
    );
    return Result.ok(
      GenresModel(
        genre: [
          for (final row in rows)
            GenreModel(
              value: row.genre,
              albumCount: row.albumCount,
              songCount: row.songCount,
            ),
        ],
      ),
    );
  }

  @override
  Future<Result<void>> scrobble(
    Connection con,
    Iterable<({String songId, DateTime time, Duration listenDuration})>
    scrobbles,
    bool submission,
    bool includeListenDuration,
  ) async {
    // The local source has no stats endpoint, so a scrobble to it is a no-op.
    // The Scrobbler owns the scrobble queue and deletes rows after a
    // successful flush, so writing a queue row here duplicated the queue
    // owner's row for every local play.
    return const Result.ok(null);
  }

  ListenBrainzConfigModel _defaultListenBrainzConfig() =>
      ListenBrainzConfigModel(
        listenBrainzUsername: null,
        scrobble: true,
        syncFeedback: false,
      );

  Future<ListenBrainzConfigModel> _loadListenBrainzConfig() async =>
      await _keyValues.loadObject(
        _listenBrainzKey,
        ListenBrainzConfigModel.fromJson,
      ) ??
      _defaultListenBrainzConfig();

  Future<void> _storeListenBrainzConfig(ListenBrainzConfigModel config) =>
      _keyValues.store(_listenBrainzKey, config.toJson());

  @override
  Future<Result<ListenBrainzConfigModel>> getListenBrainzConfig(
    Connection con,
  ) async => Result.ok(await _loadListenBrainzConfig());

  @override
  Future<Result<ListenBrainzConfigModel>> connectListenBrainz(
    Connection con,
    String token,
  ) async {
    final current = await _loadListenBrainzConfig();
    final config = ListenBrainzConfigModel(
      listenBrainzUsername: token,
      scrobble: current.scrobble,
      syncFeedback: current.syncFeedback,
    );
    await _storeListenBrainzConfig(config);
    return Result.ok(config);
  }

  @override
  Future<Result<ListenBrainzConfigModel>> updateListenBrainzConfig(
    Connection con, {
    bool? scrobble,
    bool? syncFeedback,
  }) async {
    final current = await _loadListenBrainzConfig();
    final config = ListenBrainzConfigModel(
      listenBrainzUsername: current.listenBrainzUsername,
      scrobble: scrobble ?? current.scrobble,
      syncFeedback: syncFeedback ?? current.syncFeedback,
    );
    await _storeListenBrainzConfig(config);
    return Result.ok(config);
  }

  @override
  Future<Result<ScanStatusModel>> startScan(
    Connection con, {
    bool fullScan = false,
  }) async {
    await library.scan();
    return Result.ok(await _scanStatus(fullScan: fullScan));
  }

  @override
  Future<Result<ScanStatusModel>> getScanStatus(Connection con) async {
    if (library.scanStart == null) {
      // the local source indexes itself on the first status read, so a fresh
      // install with a folder set reports the real library, not an empty one
      await library.scan();
    }
    return Result.ok(await _scanStatus());
  }

  @override
  Future<Result<ArtistsModel>> getArtists(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    // The rollups replace the per-call regrouping: every credited artist and
    // every album already has a row, so this reads the two aggregate tables
    // instead of re-deriving them from the whole song index.
    final artistRows = await database.select(
      database.localArtistAggregateTable,
    ).get();
    final albumRows = await database.select(
      database.localAlbumAggregateTable,
    ).get();
    final albumsByArtist = <String, List<LocalAlbumAggregateTableData>>{};
    for (final row in albumRows) {
      final artistId = row.albumArtistId;
      if (artistId == null) continue;
      albumsByArtist.putIfAbsent(artistId, () => []).add(row);
    }
    final artists = artistRows.toList()
      ..sort((a, b) => _compareNames(a.name, b.name));
    final groups = <String, List<ArtistID3Model>>{};
    for (final artist in artists) {
      final owned =
          albumsByArtist[artist.artistId] ??
          const <LocalAlbumAggregateTableData>[];
      final ownedSorted = owned.toList()..sort(_compareOwnedAlbums);
      final model = _artistModelFromAggregate(
        artist,
        ownedSorted.map(_albumModelFromAggregate).toList(),
      );
      groups.putIfAbsent(_indexKey(artist.name), () => []).add(model);
    }
    final keys = groups.keys.toList()..sort(_compareIndexKeys);
    return Result.ok(
      ArtistsModel(
        ignoredArticles: "The A An",
        index: [
          for (final key in keys) IndexID3Model(name: key, artist: groups[key]),
        ],
      ),
    );
  }

  @override
  Future<Result<SearchResult3Model>> search3(
    Connection con,
    String query, {
    int? artistCount,
    int? artistOffset,
    int? albumCount,
    int? albumOffset,
    int? songCount,
    int? songOffset,
    bool? onlyAlbumArtists,
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    final starredSongs = await _favoritesOfType("song");
    final target = normalize(query);

    // Albums: one filtered + paged query over the rollup. The normalised name
    // is Unicode-aware, so the substring test matches the old
    // normalize(album).contains(target); an empty query matches everything.
    final albumTable = database.localAlbumAggregateTable;
    final albumQuery = database.select(albumTable);
    if (target.isNotEmpty) {
      albumQuery.where((t) => t.normalisedName.contains(target));
    }
    albumQuery.orderBy([
      (t) => OrderingTerm.asc(t.normalisedName),
      (t) => OrderingTerm.asc(t.name),
      (t) => OrderingTerm.asc(const CustomExpression('rowid')),
    ]);
    albumQuery.limit(albumCount ?? 20, offset: albumOffset ?? 0);
    final albums =
        (await albumQuery.get()).map(_albumModelFromAggregate).toList();

    // Artists: one filtered + paged query over the rollup. onlyAlbumArtists
    // keeps artists that own at least one album (the old code's album-artist
    // restriction), reproduced as album_count > 0.
    final artistTable = database.localArtistAggregateTable;
    final artistQuery = database.select(artistTable);
    if (onlyAlbumArtists == true) {
      artistQuery.where((t) => t.albumCount.isBiggerThanValue(0));
    }
    if (target.isNotEmpty) {
      artistQuery.where((t) => t.name.contains(target));
    }
    artistQuery.orderBy([
      (t) => OrderingTerm.asc(t.name),
      (t) => OrderingTerm.asc(const CustomExpression('rowid')),
    ]);
    artistQuery.limit(artistCount ?? 20, offset: artistOffset ?? 0);
    final artistRows = await artistQuery.get();
    final albumsByArtist = <String, List<LocalAlbumAggregateTableData>>{};
    if (artistRows.isNotEmpty) {
      final ownedRows =
          await (database.select(database.localAlbumAggregateTable)
                ..where((t) => t.albumArtistId.isIn(
                      artistRows.map((row) => row.artistId).toList(),
                    ))
                ..orderBy([
                  (t) => OrderingTerm.asc(t.normalisedName),
                  (t) => OrderingTerm.asc(t.name),
                  (t) => OrderingTerm.asc(const CustomExpression('rowid')),
                ]))
              .get();
      for (final row in ownedRows) {
        final artistId = row.albumArtistId;
        if (artistId == null) continue;
        albumsByArtist.putIfAbsent(artistId, () => []).add(row);
      }
    }
    final artists = [
      for (final artist in artistRows)
        _artistModelFromAggregate(
          artist,
          (albumsByArtist[artist.artistId] ?? const [])
              .map(_albumModelFromAggregate)
              .toList(),
        ),
    ];

    // Songs: title/artist/album are nullable, which drift's typed string
    // operators don't cover, so filter + sort + page run as one parameterised
    // query returning just the page's ids. instr(lower(trim(col)), ?) > 0
    // reproduces the old normalize(value).contains(target) substring test.
    final songsTable = database.localSongsTable;
    final songWhere = target.isEmpty
        ? 'state = ?'
        : 'state = ? AND (instr(lower(trim(title)), ?) > 0'
              ' OR instr(lower(trim(artist)), ?) > 0'
              ' OR instr(lower(trim(album)), ?) > 0)';
    final songVariables = <Variable>[
      Variable.withString("indexed"),
      if (target.isNotEmpty) ...[
        Variable.withString(target),
        Variable.withString(target),
        Variable.withString(target),
      ],
      Variable.withInt(songCount ?? 20),
      Variable.withInt(songOffset ?? 0),
    ];
    final songUuids =
        await database
            .customSelect(
              'SELECT uuid FROM local_songs WHERE $songWhere'
              ' ORDER BY lower(trim(title)), title, rowid'
              ' LIMIT ? OFFSET ?',
              variables: songVariables,
              readsFrom: {songsTable},
            )
            .get()
            .then((rows) => rows.map((row) => row.read<String>('uuid')).toList());
    final songs = <ChildModel>[];
    if (songUuids.isNotEmpty) {
      final rows =
          await (database.select(songsTable)
                ..where(
                  (t) => t.state.equals("indexed") & t.uuid.isIn(songUuids),
                ))
              .get();
      final byUuid = {for (final row in rows) row.uuid: row};
      songs.addAll(
        _children(
          [for (final uuid in songUuids) byUuid[uuid]!],
          starredSongs: starredSongs,
        ),
      );
    }

    return Result.ok(
      SearchResult3Model(song: songs, album: albums, artist: artists),
    );
  }

  @override
  Future<Result<AlbumList2Model>> getAlbumList2(
    Connection con,
    AlbumListType type, {
    int? size,
    int? offset,
    int? fromYear,
    int? toYear,
    String? genre,
    String? seed,
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    // Paging clamps mirror the old `_page`: a negative size is an empty page,
    // a negative offset starts at the first row.
    final rawSize = size ?? 10;
    final rawOffset = offset ?? 0;
    final pageSize = rawSize < 0 ? 0 : rawSize;
    final pageOffset = rawOffset < 0 ? 0 : rawOffset;
    final seedValue = seed ?? "crossonic";

    // The seeded draws hash a caller-supplied seed into the order, which no
    // index can serve: they read the rollup, draw the page in Dart, and map
    // it — the same deterministic draw the per-call regrouping produced.
    if (type == AlbumListType.frequent || type == AlbumListType.random) {
      final rows = await database.select(
        database.localAlbumAggregateTable,
      ).get();
      rows.sort(
        (a, b) => _seededKey(seedValue, a.albumId).compareTo(
          _seededKey(seedValue, b.albumId),
        ),
      );
      final paged = _page(rows, rawSize, rawOffset);
      return Result.ok(
        AlbumList2Model(album: paged.map(_albumModelFromAggregate).toList()),
      );
    }

    // Every other sort is a single ORDER BY + LIMIT/OFFSET query against the
    // album rollup. The normalised columns carry the Unicode-aware sort keys
    // the Dart comparator used; `rowid` is the deterministic tie-break that
    // preserves the old insertion order for equal keys.
    final query = database.select(database.localAlbumAggregateTable);
    switch (type) {
      case AlbumListType.byYear:
        final byYearDesc =
            fromYear != null && toYear != null && fromYear > toYear;
        final minYear = fromYear != null && toYear != null
            ? (fromYear < toYear ? fromYear : toYear)
            : fromYear;
        final maxYear = fromYear != null && toYear != null
            ? (fromYear > toYear ? fromYear : toYear)
            : toYear;
        query.where((t) => t.year.isNotNull());
        if (minYear != null) {
          query.where((t) => t.year.isBiggerOrEqualValue(minYear));
        }
        if (maxYear != null) {
          query.where((t) => t.year.isSmallerOrEqualValue(maxYear));
        }
        query.orderBy([
          if (byYearDesc)
            (t) => OrderingTerm.desc(t.year, nulls: NullsOrder.last)
          else
            (t) => OrderingTerm.asc(t.year, nulls: NullsOrder.last),
          (t) => OrderingTerm.asc(t.normalisedName),
          (t) => OrderingTerm.asc(t.name),
          (t) => OrderingTerm.asc(const CustomExpression('rowid')),
        ]);
      case AlbumListType.byGenre:
        if (genre != null) {
          // Resolve the query genre to the exact top_genre values it matches
          // (trim/case-insensitive, Unicode-aware) through the small genre
          // rollup, then match them with a parameterised IN.
          final target = normalize(genre);
          final genreRows = await database.select(
            database.localGenreAggregateTable,
          ).get();
          final matches = genreRows
              .map((row) => row.genre)
              .where((value) => normalize(value) == target)
              .toSet();
          if (matches.isEmpty) {
            return Result.ok(AlbumList2Model(album: const []));
          }
          query.where((t) => t.topGenre.isIn(matches));
        }
        query.orderBy([
          (t) => OrderingTerm.asc(t.normalisedName),
          (t) => OrderingTerm.asc(t.name),
          (t) => OrderingTerm.asc(const CustomExpression('rowid')),
        ]);
      case AlbumListType.starred:
        query.where((t) => t.starred.equals(true));
        query.orderBy([
          (t) => OrderingTerm.desc(t.starredAt, nulls: NullsOrder.last),
          (t) => OrderingTerm.asc(const CustomExpression('rowid')),
        ]);
      case AlbumListType.alphabeticalByName:
        query.orderBy([
          (t) => OrderingTerm.asc(t.normalisedName),
          (t) => OrderingTerm.asc(t.name),
          (t) => OrderingTerm.asc(const CustomExpression('rowid')),
        ]);
      case AlbumListType.alphabeticalByArtist:
        query.orderBy([
          (t) => OrderingTerm.asc(
            t.normalisedAlbumArtist,
            nulls: NullsOrder.first,
          ),
          (t) => OrderingTerm.asc(t.albumArtistName),
          (t) => OrderingTerm.asc(t.normalisedName),
          (t) => OrderingTerm.asc(t.name),
          (t) => OrderingTerm.asc(const CustomExpression('rowid')),
        ]);
      case AlbumListType.newest:
      case AlbumListType.recent:
        query.orderBy([
          (t) => OrderingTerm.desc(t.newestAddedAt),
          (t) => OrderingTerm.asc(const CustomExpression('rowid')),
        ]);
      case AlbumListType.highest:
        query.orderBy([
          (t) => OrderingTerm.desc(t.year, nulls: NullsOrder.last),
          (t) => OrderingTerm.asc(t.normalisedName),
          (t) => OrderingTerm.asc(t.name),
          (t) => OrderingTerm.asc(const CustomExpression('rowid')),
        ]);
      case AlbumListType.frequent:
      case AlbumListType.random:
        // Handled by the seeded draw above.
        break;
    }
    query.limit(pageSize, offset: pageOffset);
    final rows = await query.get();
    return Result.ok(
      AlbumList2Model(album: rows.map(_albumModelFromAggregate).toList()),
    );
  }

  @override
  Future<Result<ArtistInfo2Model>> getArtistInfo2(
    Connection con,
    String id, {
    int? count,
    bool? includeNotPresent,
  }) async => Result.ok(
    ArtistInfo2Model(
      biography: null,
      musicBrainzId: null,
      lastFmUrl: null,
      smallImageUrl: null,
      mediumImageUrl: null,
      largeImageUrl: null,
      similarArtist: const [],
    ),
  );

  @override
  Future<Result<ArtistID3Model>> getArtist(Connection con, String id) async {
    await _ensureAggregates();
    final rawId = scopeRawId(id);
    final artist = await (database.select(
      database.localArtistAggregateTable,
    )..where((t) => t.artistId.equals(rawId))).getSingleOrNull();
    if (artist == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown artist: $id"),
      );
    }
    // The artist's owned albums come straight from the per-artist index, in
    // the name order the old regrouping sorted them into.
    final ownedRows = await (database.select(
      database.localAlbumAggregateTable,
    )
          ..where((t) => t.albumArtistId.equals(rawId))
          ..orderBy([
            (t) => OrderingTerm.asc(t.normalisedName),
            (t) => OrderingTerm.asc(t.name),
            (t) => OrderingTerm.asc(const CustomExpression('rowid')),
          ]))
        .get();
    return Result.ok(
      _artistModelFromAggregate(
        artist,
        ownedRows.map(_albumModelFromAggregate).toList(),
      ),
    );
  }

  @override
  Future<Result<AppearsOnModel>> getAppearsOn(
    Connection con,
    String artistId, {
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    final rawId = scopeRawId(artistId);
    final artistAgg =
        await (database.select(database.localArtistAggregateTable)
              ..where((t) => t.artistId.equals(rawId)))
            .getSingleOrNull();
    if (artistAgg == null) {
      return Result.ok(AppearsOnModel(album: const []));
    }
    // Albums the artist is credited on — the `artist` field or the credited
    // `artists` list — the old code's per-group credit scan pushed into one
    // query. The album id is a Dart hash, so the distinct (album, album-
    // artist) pairs are resolved to ids in Dart; pending/failed rows excluded.
    final songsTable = database.localSongsTable;
    final credited =
        await database
            .customSelect(
              "SELECT DISTINCT album, COALESCE(album_artist, artist, '') AS eff_artist"
              " FROM local_songs WHERE state = ? AND album IS NOT NULL"
              " AND (lower(trim(artist)) = lower(trim(?))"
              " OR EXISTS(SELECT 1 FROM json_each(artists) je"
              " WHERE lower(trim(je.value)) = lower(trim(?))))",
              variables: [
                Variable.withString("indexed"),
                Variable.withString(artistAgg.name),
                Variable.withString(artistAgg.name),
              ],
              readsFrom: {songsTable},
            )
            .get();
    final albumIds = <String>{};
    for (final row in credited) {
      // The query guarantees album IS NOT NULL, and eff_artist is a COALESCE,
      // so both reads are non-null.
      final album = row.read<String>('album');
      albumIds.add(localAlbumId(album, row.read<String>('eff_artist')));
    }
    if (albumIds.isEmpty) {
      return Result.ok(AppearsOnModel(album: const []));
    }
    // Drop the albums the artist IS the album artist of (the old code's
    // exclusion — an empty album artist has a null id and stays), then serve
    // the rest from the rollup sorted by album name.
    final appearances =
        await (database.select(database.localAlbumAggregateTable)
              ..where(
                (t) =>
                    t.albumId.isIn(albumIds.toList()) &
                    (t.albumArtistId.isNull() |
                        t.albumArtistId.equals(rawId).not()),
              ))
            .get();
    appearances.sort((a, b) => _compareNames(a.name, b.name));
    return Result.ok(
      AppearsOnModel(
        album: appearances.map(_albumModelFromAggregate).toList(),
      ),
    );
  }

  @override
  Future<Result<AlbumVersionsModel>> getAlternateAlbumVersions(
    Connection con,
    String albumId, {
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    final rawId = scopeRawId(albumId);
    final albumTable = database.localAlbumAggregateTable;
    final current =
        await (database.select(albumTable)
              ..where((t) => t.albumId.equals(rawId)))
            .getSingleOrNull();
    if (current == null) {
      return Result.ok(AlbumVersionsModel(album: const []));
    }
    // Same normalised album name, a different album artist — the old code's
    // regroup over every album; the rollup's normalisedName is the index key,
    // so this is one targeted query, never a full-table load.
    final others =
        await (database.select(albumTable)
              ..where((t) => t.normalisedName.equals(current.normalisedName))
              ..orderBy([(t) => OrderingTerm.asc(t.albumArtistName)]))
            .get();
    final versions =
        others
            .where(
              (row) =>
                  row.albumId != rawId &&
                  row.albumArtistName != current.albumArtistName,
            )
            .toList()
          ..sort(
            (a, b) => _compareNames(a.albumArtistName, b.albumArtistName),
          );
    return Result.ok(
      AlbumVersionsModel(
        album: versions.map(_albumModelFromAggregate).toList(),
      ),
    );
  }

  @override
  Future<Result<AlbumInfoModel>> getAlbumInfo2(
    Connection con,
    String id,
  ) async => Result.ok(
    AlbumInfoModel(
      notes: null,
      musicBrainzId: null,
      lastFmUrl: null,
      smallImageUrl: null,
      mediumImageUrl: null,
      largeImageUrl: null,
    ),
  );

  @override
  Future<Result<AlbumID3Model>> getAlbum(Connection con, String id) async {
    await _ensureAggregates();
    final rawId = scopeRawId(id);
    final album =
        await (database.select(database.localAlbumAggregateTable)
              ..where((t) => t.albumId.equals(rawId)))
            .getSingleOrNull();
    if (album == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown album: $id"),
      );
    }
    final starredSongs = await _favoritesOfType("song");
    // The album's indexed tracks, matched the way the old regroup keyed them:
    // the same normalised (album, album-artist) pair. One targeted query,
    // never a full-table load; the rows are then fetched by id.
    final songsTable = database.localSongsTable;
    final songUuids =
        await database
            .customSelect(
              "SELECT uuid FROM local_songs WHERE state = ? AND album IS NOT NULL"
              " AND lower(trim(album)) = lower(trim(?))"
              " AND lower(trim(COALESCE(album_artist, artist, ''))) = lower(trim(?))",
              variables: [
                Variable.withString("indexed"),
                Variable.withString(album.name),
                Variable.withString(album.albumArtistName),
              ],
              readsFrom: {songsTable},
            )
            .get()
            .then(
              (rows) => rows.map((row) => row.read<String>('uuid')).toList(),
            );
    final rows = songUuids.isEmpty
        ? <LocalSongsTableData>[]
        : await (database.select(songsTable)
              ..where(
                (t) => t.state.equals("indexed") & t.uuid.isIn(songUuids),
              ))
            .get();
    rows.sort(_compareTracks);
    return Result.ok(
      _albumModelFromAggregate(album, song: _children(rows, starredSongs: starredSongs)),
    );
  }

  @override
  Future<Result<void>> star(
    Connection con, {
    Iterable<String> ids = const [],
    Iterable<String> albumIds = const [],
    Iterable<String> artistIds = const [],
  }) async {
    final entries = <({String id, String type})>[
      for (final id in ids) (id: _localScopedId(id), type: "song"),
      for (final id in albumIds) (id: _localScopedId(id), type: "album"),
      for (final id in artistIds) (id: _localScopedId(id), type: "artist"),
    ];
    if (entries.isEmpty) return const Result.ok(null);
    final now = DateTime.now();
    await database.managers.favoritesTable.bulkCreate(
      (o) => entries.map(
        (entry) => o(id: entry.id, starred: now, type: entry.type),
      ),
      mode: InsertMode.replace,
    );
    // Album and artist stars flip the rollups' star-date columns — cached so
    // the aggregate-served reads stay in step with the favorites table — using
    // the same instant the favorites row carries. Song stars have no aggregate
    // column and so touch nothing here.
    await _aggregates.setAlbumStarred(albumIds, starred: true, at: now);
    await _aggregates.setArtistStarred(artistIds, starred: true, at: now);
    return const Result.ok(null);
  }

  @override
  Future<Result<void>> unstar(
    Connection con, {
    Iterable<String> ids = const [],
    Iterable<String> albumIds = const [],
    Iterable<String> artistIds = const [],
  }) async {
    final songIds = ids.map(_localScopedId).toList();
    final albums = albumIds.map(_localScopedId).toList();
    final artists = artistIds.map(_localScopedId).toList();
    if (songIds.isNotEmpty) {
      await database.managers.favoritesTable
          .filter((f) => f.type.equals("song") & f.id.isIn(songIds))
          .delete();
    }
    if (albums.isNotEmpty) {
      await database.managers.favoritesTable
          .filter((f) => f.type.equals("album") & f.id.isIn(albums))
          .delete();
    }
    if (artists.isNotEmpty) {
      await database.managers.favoritesTable
          .filter((f) => f.type.equals("artist") & f.id.isIn(artists))
          .delete();
    }
    await _aggregates.setAlbumStarred(albumIds, starred: false);
    await _aggregates.setArtistStarred(artistIds, starred: false);
    return const Result.ok(null);
  }

  @override
  Future<Result<Starred2Model>> getStarred2(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    final starredSongs = await _favoritesOfType("song");
    final starredAlbums = await _favoritesOfType("album");
    final starredArtists = await _favoritesOfType("artist");

    // Starred songs: the favorites' ids pick the indexed rows directly —
    // never a full-table load — in the old title order.
    final songsTable = database.localSongsTable;
    final songUuids = starredSongs.keys.toList();
    final songRows = songUuids.isEmpty
        ? <LocalSongsTableData>[]
        : await (database.select(songsTable)
              ..where(
                (t) => t.state.equals("indexed") & t.uuid.isIn(songUuids),
              ))
            .get();
    songRows.sort((a, b) => _compareNames(a.title ?? "", b.title ?? ""));
    final songs = _children(songRows, starredSongs: starredSongs);

    // Starred albums: the rollup rows the favorites point at, by name.
    final albumIds = starredAlbums.keys.toList();
    final albumRows = albumIds.isEmpty
        ? <LocalAlbumAggregateTableData>[]
        : await (database.select(database.localAlbumAggregateTable)
              ..where((t) => t.albumId.isIn(albumIds)))
            .get();
    albumRows.sort((a, b) => _compareNames(a.name, b.name));
    final albums = albumRows.map(_albumModelFromAggregate).toList();

    // Starred artists: the rollup rows the favorites point at, each with the
    // albums it is the album artist of — the same order getArtist serves.
    final artistIds = starredArtists.keys.toList();
    final artistRows = artistIds.isEmpty
        ? <LocalArtistAggregateTableData>[]
        : await (database.select(database.localArtistAggregateTable)
              ..where((t) => t.artistId.isIn(artistIds)))
            .get();
    final artists = <ArtistID3Model>[];
    for (final artist in artistRows) {
      final owned =
          await (database.select(database.localAlbumAggregateTable)
                ..where((t) => t.albumArtistId.equals(artist.artistId))
                ..orderBy([
                  (t) => OrderingTerm.asc(t.normalisedName),
                  (t) => OrderingTerm.asc(t.name),
                  (t) => OrderingTerm.asc(const CustomExpression('rowid')),
                ]))
              .get();
      artists.add(
        _artistModelFromAggregate(
          artist,
          owned.map(_albumModelFromAggregate).toList(),
        ),
      );
    }
    artists.sort((a, b) => _compareNames(a.name, b.name));

    return Result.ok(
      Starred2Model(song: songs, album: albums, artist: artists),
    );
  }

  @override
  Future<Result<RandomSongsModel>> getRandomSongs(
    Connection con, {
    int? size,
    int? offset,
    String? seed,
    String? genre,
    int? fromYear,
    int? toYear,
    List<int> musicFolderIds = const [],
  }) async {
    await _ensureAggregates();
    final starredSongs = await _favoritesOfType("song");
    final seedValue = seed ?? "crossonic";
    final target = genre == null ? null : normalize(genre);

    // Filter in SQL (genre resolved through the rollup, year range), draw the
    // seeded page over the matching ids in Dart — the order is a hash of the
    // caller seed, which no index can serve — and fetch just that page's rows.
    final songs = database.localSongsTable;
    final idQuery = database.selectOnly(songs)
      ..addColumns([songs.uuid])
      ..where(songs.state.equals("indexed"));
    if (target != null) {
      final genreRows = await database.select(
        database.localGenreAggregateTable,
      ).get();
      final matches = genreRows
          .map((row) => row.genre)
          .where((value) => normalize(value) == target)
          .toSet();
      if (matches.isEmpty) {
        return Result.ok(RandomSongsModel(song: const []));
      }
      idQuery.where(songs.genre.isIn(matches));
    }
    if (fromYear != null) {
      idQuery.where(songs.year.isBiggerOrEqualValue(fromYear));
    }
    if (toYear != null) {
      idQuery.where(songs.year.isSmallerOrEqualValue(toYear));
    }
    final idRows = await idQuery.get();
    final uuids = idRows
        .map((row) => row.read(songs.uuid))
        .whereType<String>()
        .toList();
    uuids.sort(
      (a, b) => _seededKey(seedValue, a).compareTo(_seededKey(seedValue, b)),
    );
    final paged = _page(uuids, size ?? 10, offset ?? 0);
    if (paged.isEmpty) {
      return Result.ok(RandomSongsModel(song: const []));
    }
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.state.equals("indexed") & t.uuid.isIn(paged))).get();
    final byUuid = {for (final row in rows) row.uuid: row};
    final songs2 = _children(
      [for (final uuid in paged) byUuid[uuid]!],
      starredSongs: starredSongs,
    );
    return Result.ok(RandomSongsModel(song: songs2));
  }

  /// Reads a cached cover as raw bytes. Local-only: the base class has no such
  /// method because real servers hand out a URL instead.
  Future<Result<Uint8List>> getCoverArt(String coverId, {int? size}) async {
    final reader = covers;
    if (reader == null) {
      return Result.error(
        SubsonicException(
          SubsonicErrorCode.notFound,
          "Unknown cover: $coverId",
        ),
      );
    }
    final bytes = await reader.readCoverBytes(coverId, size ?? 1024);
    if (bytes == null) {
      return Result.error(
        SubsonicException(
          SubsonicErrorCode.notFound,
          "Unknown cover: $coverId",
        ),
      );
    }
    return Result.ok(bytes);
  }

  /// The local file of a song: the content URI for a SAF-backed row, the
  /// absolute path otherwise, null when the index has no such song. Thin alias
  /// over [LocalLibrarySource.localPathFor], which the player also uses.
  Future<String?> localPathFor(String scopedSongId) =>
      library.localPathFor(scopedSongId);

  @override
  Future<Result<MusicFoldersModel>> getMusicFolders(Connection con) async {
    final songsTable = database.localSongsTable;
    // The folder's song count is an aggregate — a COUNT, never a full load.
    final countRow = await database
        .customSelect(
          'SELECT COUNT(*) AS song_count FROM local_songs WHERE state = ?',
          variables: [Variable.withString('indexed')],
          readsFrom: {songsTable},
        )
        .getSingle();
    return Result.ok(
      MusicFoldersModel(
        musicFolder: [
          MusicFolderModel(
            id: 1,
            name: library.libraryLabel,
            songCount: countRow.read<int>('song_count'),
          ),
        ],
      ),
    );
  }

  @override
  Future<Result<void>> ping(Connection con) async => const Result.ok(null);

  @override
  Future<Result<Iterable<OpenSubsonicExtensionModel>>>
  getOpenSubsonicExtensions(Connection con) async =>
      const Result.ok(<OpenSubsonicExtensionModel>[]);

  @override
  Future<Result<TokenInfoModel>> tokenInfo(Connection con) async =>
      Result.ok(TokenInfoModel(username: "local"));

  @override
  Future<Result<ServerInfo>> fetchServerInfo(Uri baseUri) async => Result.ok(
    ServerInfo(
      subsonicVersion: "1.15.0",
      serverVersion: "crossonic-local",
      type: "crossonic-local",
      isOpenSubsonic: true,
      isCrossonic: false,
      crossonicVersion: null,
    ),
  );
}
