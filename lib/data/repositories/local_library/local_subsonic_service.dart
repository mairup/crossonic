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
    coverArt: row.coverArt,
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
    final pattern = RegExp(r"^\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]");
    final lines = <StructuredLyricsLine>[];
    for (final raw in rawLines) {
      final text = raw.endsWith("\r") ? raw.substring(0, raw.length - 1) : raw;
      final starts = <double>[];
      var remaining = text;
      while (true) {
        final match = pattern.firstMatch(remaining);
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
        lines.add((value: text, start: null));
      } else {
        for (final start in starts) {
          lines.add((value: remaining.trimLeft(), start: start));
        }
      }
    }
    return lines;
  }

  Future<ScanStatusModel> _scanStatus({bool? fullScan}) async {
    final rows = await _indexedRows();
    DateTime? lastScan;
    for (final row in rows) {
      if (lastScan == null || row.scannedAt.isAfter(lastScan)) {
        lastScan = row.scannedAt;
      }
    }
    return ScanStatusModel(
      scanning: library.scanning,
      count: rows.length,
      lastScan: lastScan,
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

  Future<List<LocalSongsTableData>> _indexedRows() => (database.select(
    database.localSongsTable,
  )..where((t) => t.state.equals("indexed"))).get();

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
      coverArt: row.hasCover ? row.coverId : null,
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
      artistId: artist == null ? null : localArtistId(artist),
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
          .map((name) => (id: localArtistId(name), name: name))
          .toList(),
      displayArtist: artist,
      albumArtists: [(id: localArtistId(albumArtist), name: albumArtist)],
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

  List<ChildModel> _children(Iterable<LocalSongsTableData> rows) =>
      rows.map(_child).toList();

  Map<String, List<LocalSongsTableData>> _albumRows(
    Iterable<LocalSongsTableData> rows,
  ) {
    final groups = <String, List<LocalSongsTableData>>{};
    for (final row in rows) {
      final album = row.album;
      if (album == null) continue;
      final id = localAlbumId(album, _albumArtistOf(row));
      groups.putIfAbsent(id, () => []).add(row);
    }
    return groups;
  }

  String? _coverSource(Iterable<LocalSongsTableData> rows) {
    for (final row in rows) {
      if (row.hasCover) return row.uuid;
    }
    return null;
  }

  int? _albumYear(Iterable<LocalSongsTableData> rows) {
    int? year;
    for (final row in rows) {
      final value = row.year;
      if (value == null) continue;
      if (year == null || value < year) year = value;
    }
    return year == 0 ? null : year;
  }

  String? _mostCommonGenre(Iterable<LocalSongsTableData> rows) {
    final counts = <String, int>{};
    for (final row in rows) {
      final genre = row.genre;
      if (genre == null || genre.isEmpty) continue;
      counts.update(genre, (value) => value + 1, ifAbsent: () => 1);
    }
    String? best;
    var bestCount = 0;
    for (final entry in counts.entries) {
      if (entry.value > bestCount) {
        best = entry.key;
        bestCount = entry.value;
      }
    }
    return best;
  }

  int _compareNullableInt(int? a, int? b) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }

  int _compareTracks(LocalSongsTableData a, LocalSongsTableData b) {
    final disc = _compareNullableInt(a.discNumber, b.discNumber);
    if (disc != 0) return disc;
    final track = _compareNullableInt(a.trackNumber, b.trackNumber);
    if (track != 0) return track;
    return (a.title ?? "").compareTo(b.title ?? "");
  }

  AlbumID3Model _albumModel(
    List<LocalSongsTableData> rows,
    String? coverSource,
    DateTime? starredDate, {
    bool withSongs = true,
  }) {
    final first = rows.first;
    final album = first.album ?? "";
    final albumArtist = _albumArtistOf(first);
    final albumId = localAlbumId(album, albumArtist);
    final songs = _children(rows.toList()..sort(_compareTracks));
    final duration = songs.fold<int>(
      0,
      (sum, song) => sum + (song.duration ?? 0),
    );
    final created = rows
        .map((row) => row.scannedAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    return AlbumID3Model(
      id: albumId,
      name: album,
      version: null,
      artist: albumArtist,
      artistId: localArtistId(albumArtist),
      coverArt: coverSource,
      songCount: rows.length,
      duration: duration,
      playCount: null,
      created: created,
      starred: starredDate,
      year: _albumYear(rows),
      genre: _mostCommonGenre(rows),
      played: null,
      userRating: null,
      averageRating: null,
      recordLabels: null,
      musicBrainzId: null,
      releaseMbid: null,
      genres: null,
      artists: null,
      displayArtist: albumArtist,
      releaseTypes: null,
      moods: null,
      sortName: null,
      originalReleaseDate: null,
      releaseDate: null,
      isCompilation: null,
      explicitStatus: null,
      discTitles: null,
      song: withSongs ? songs : null,
    );
  }

  Set<String> _artistNames(Iterable<LocalSongsTableData> rows) {
    final names = <String>{};
    for (final row in rows) {
      final artist = row.artist;
      if (artist != null && artist.isNotEmpty) names.add(artist);
      for (final name in row.artists) {
        if (name.isNotEmpty) names.add(name);
      }
    }
    return names;
  }

  Set<String> _artistCandidates(Iterable<LocalSongsTableData> rows) {
    final names = _artistNames(rows);
    for (final row in rows) {
      final albumArtist = row.albumArtist;
      if (albumArtist != null && albumArtist.isNotEmpty) {
        names.add(albumArtist);
      }
    }
    return names;
  }

  ArtistID3Model _artistModel(
    String name,
    Iterable<LocalSongsTableData> rows,
    Map<String, List<LocalSongsTableData>> albums,
    Map<String, DateTime> starredAlbums,
    DateTime? starred,
  ) {
    final owned =
        albums.entries
            .where((entry) => _albumArtistOf(entry.value.first) == name)
            .toList()
          ..sort(
            (a, b) => (a.value.first.album ?? "")
                .toLowerCase()
                .compareTo((b.value.first.album ?? "").toLowerCase()),
          );
    final artistAlbums = owned
        .map(
          (entry) => _albumModel(
            entry.value,
            _coverSource(entry.value),
            starredAlbums[entry.key],
            withSongs: false,
          ),
        )
        .toList();
    // the artist cover is the cover of the artist's first album by name: it
    // matches the album list the artist page shows and is stable across rescans
    final cover = owned.isEmpty ? null : _coverSource(owned.first.value);
    return ArtistID3Model(
      id: localArtistId(name),
      name: name,
      coverArt: cover,
      artistImageUrl: null,
      albumCount: artistAlbums.length,
      starred: starred,
      musicBrainzId: null,
      sortName: null,
      roles: null,
      userRating: null,
      averageRating: null,
      album: artistAlbums,
    );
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
    final byId = {for (final song in indexed) song.uuid: song};
    final entries = <ChildModel>[];
    for (final song in songs) {
      final indexedSong = byId[scopeRawId(song.songId)];
      if (indexedSong != null) entries.add(_child(indexedSong));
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
    final now = DateTime.now();
    await database
        .into(database.playlistTable)
        .insert(
          PlaylistTableCompanion.insert(
            id: rowId,
            name: playlistName ?? "Playlist",
            songCount: songs.length,
            durationMs: _playlistDurationMs(songs, durations),
            created: now,
            changed: now,
          ),
        );
    if (songs.isNotEmpty) {
      final foreignKeys = await _disableForeignKeys();
      try {
        await database.managers.playlistSongTable.bulkCreate(
          (o) => songs.asMap().entries.map(
            (entry) => o(
              playlistId: rowId,
              index: entry.key,
              songId: _localScopedId(entry.value),
            ),
          ),
        );
      } finally {
        await _restoreForeignKeys(foreignKeys);
      }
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
    return Result.ok(_child(row));
  }

  String _seededKey(String seed, String id) =>
      sha256.convert(utf8.encode("$seed$id")).toString();

  List<T> _page<T>(List<T> items, int size, int offset) {
    if (offset >= items.length) return const [];
    final end = offset + size;
    return items.sublist(offset, end > items.length ? items.length : end);
  }

  String _normalizedAlbumName(String name) => normalize(name);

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
    final rows = await _indexedRows();
    final starredSongs = starred
        ? await _favoritesOfType("song")
        : const <String, DateTime>{};
    final genreSet = genres.map(normalize).toSet();
    final artistIdSet = artistIds.map(scopeRawId).toSet();
    final albumIdSet = albumIds.map(scopeRawId).toSet();
    final query = search?.trim().toLowerCase();
    final seedValue = seed ?? "crossonic";

    final filtered = rows.where((row) {
      if (query != null && query.isNotEmpty) {
        final haystack = [
          row.title,
          row.artist,
          row.album,
        ].whereType<String>().map((value) => value.toLowerCase());
        if (!haystack.any((value) => value.contains(query))) return false;
      }
      if (starred && !starredSongs.containsKey(row.uuid)) return false;
      if (fromYear != null && (row.year == null || row.year! < fromYear)) {
        return false;
      }
      if (toYear != null && (row.year == null || row.year! > toYear)) {
        return false;
      }
      if (genreSet.isNotEmpty) {
        final genre = row.genre;
        if (genre == null || !genreSet.contains(normalize(genre))) {
          return false;
        }
      }
      if (artistIdSet.isNotEmpty) {
        final names = {if (row.artist != null) row.artist!, ...row.artists};
        final matches = names.any(
          (name) => artistIdSet.contains(localArtistId(name)),
        );
        if (!matches) return false;
      }
      if (albumIdSet.isNotEmpty) {
        final albumId = _albumIdOf(row);
        if (albumId == null || !albumIdSet.contains(albumId)) return false;
      }
      return true;
    }).toList();

    int compare(LocalSongsTableData a, LocalSongsTableData b) {
      switch (orderBy) {
        case SongsSortMode.release:
          return _compareNullableInt(a.year, b.year);
        case SongsSortMode.added:
          return a.scannedAt.compareTo(b.scannedAt);
        case SongsSortMode.starred:
          final aStar = starredSongs[a.uuid];
          final bStar = starredSongs[b.uuid];
          if (aStar == null && bStar == null) return 0;
          if (aStar == null) return 1;
          if (bStar == null) return -1;
          return aStar.compareTo(bStar);
        case SongsSortMode.random:
          final aKey = _seededKey(seedValue, a.uuid);
          final bKey = _seededKey(seedValue, b.uuid);
          return aKey.compareTo(bKey);
        case SongsSortMode.title:
        case SongsSortMode.lastPlayed:
        case SongsSortMode.playCount:
        case SongsSortMode.bpm:
        case null:
          return _compareNames(a.title ?? "", b.title ?? "");
      }
    }

    filtered.sort((a, b) {
      final result = compare(a, b);
      if (result != 0) return orderDesc ? -result : result;
      return a.uuid.compareTo(b.uuid);
    });
    final songs = _children(filtered)
        .map(
          (song) => starredSongs.containsKey(song.id)
              ? _withStarred(song, starredSongs[song.id])
              : song,
        )
        .toList();

    return Result.ok(
      SongsModel(song: _page(songs, count ?? 10, offset ?? 0).toList()),
    );
  }

  ChildModel _withStarred(ChildModel song, DateTime? starred) => ChildModel(
    id: song.id,
    parent: song.parent,
    isDir: song.isDir,
    title: song.title,
    album: song.album,
    artist: song.artist,
    track: song.track,
    year: song.year,
    genre: song.genre,
    coverArt: song.coverArt,
    size: song.size,
    contentType: song.contentType,
    suffix: song.suffix,
    transcodedContentType: song.transcodedContentType,
    transcodedSuffix: song.transcodedSuffix,
    duration: song.duration,
    bitRate: song.bitRate,
    bitDepth: song.bitDepth,
    samplingRate: song.samplingRate,
    channelCount: song.channelCount,
    path: song.path,
    isVideo: song.isVideo,
    userRating: song.userRating,
    averageRating: song.averageRating,
    playCount: song.playCount,
    discNumber: song.discNumber,
    created: song.created,
    starred: starred,
    albumId: song.albumId,
    artistId: song.artistId,
    type: song.type,
    mediaType: song.mediaType,
    bookmarkPosition: song.bookmarkPosition,
    originalWidth: song.originalWidth,
    originalHeight: song.originalHeight,
    played: song.played,
    bpm: song.bpm,
    comment: song.comment,
    sortName: song.sortName,
    musicBrainzId: song.musicBrainzId,
    genres: song.genres,
    artists: song.artists,
    displayArtist: song.displayArtist,
    albumArtists: song.albumArtists,
    displayAlbumArtist: song.displayAlbumArtist,
    contributors: song.contributors,
    displayComposer: song.displayComposer,
    moods: song.moods,
    replayGain: song.replayGain,
    explicitStatus: song.explicitStatus,
    originalReleaseDate: song.originalReleaseDate,
    releaseDate: song.releaseDate,
  );

  @override
  Future<Result<SongsModel>> getSongsByGenre(
    Connection con,
    String genre, {
    int? count,
    int? offset,
    List<int> musicFolderIds = const [],
  }) async {
    final rows = await _indexedRows();
    final target = normalize(genre);
    final filtered =
        rows
            .where(
              (row) => row.genre != null && normalize(row.genre!) == target,
            )
            .toList()
          ..sort((a, b) => _compareNames(a.title ?? "", b.title ?? ""));
    final songs = _children(filtered).toList();
    return Result.ok(
      SongsModel(song: _page(songs, count ?? 10, offset ?? 0).toList()),
    );
  }

  @override
  Future<Result<LyricsModel>> getLyrics(
    Connection con,
    String artist,
    String title,
  ) async {
    final targetArtist = normalize(artist);
    final targetTitle = normalize(title);
    LocalSongsTableData? row;
    for (final candidate in await _indexedRows()) {
      if (normalize(candidate.artist ?? "") == targetArtist &&
          normalize(candidate.title ?? "") == targetTitle) {
        row = candidate;
        break;
      }
    }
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
    return Result.ok(
      LyricsListModel(
        structuredLyrics: [
          StructuredLyricsModel(
            lang: "zxx",
            synced: true,
            line: _parseLyrics(text),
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
    final rows = await _indexedRows();
    final songCounts = <String, int>{};
    final albumKeys = <String, Set<String>>{};
    for (final row in rows) {
      final genre = row.genre;
      if (genre == null || genre.isEmpty) continue;
      songCounts.update(genre, (value) => value + 1, ifAbsent: () => 1);
      final album = row.album;
      if (album != null) {
        albumKeys
            .putIfAbsent(genre, () => <String>{})
            .add(localAlbumId(album, _albumArtistOf(row)));
      }
    }
    final genres = songCounts.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return Result.ok(
      GenresModel(
        genre: [
          for (final genre in genres)
            GenreModel(
              value: genre,
              albumCount: albumKeys[genre]?.length ?? 0,
              songCount: songCounts[genre]!,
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
    final items = scrobbles.toList();
    if (items.isEmpty) return const Result.ok(null);
    final durations = await _durationsFor(items.map((item) => item.songId));
    await database.managers.scrobbleTable.bulkCreate(
      (o) => items.map(
        (item) => o(
          songId: _localScopedId(item.songId),
          startTime: item.time,
          listenDurationMs: item.listenDuration.inMilliseconds,
          songDurationMs: Value(durations[scopeRawId(item.songId)]),
        ),
      ),
      mode: InsertMode.replace,
    );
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
    final rows = await _indexedRows();
    final albums = _albumRows(rows);
    final starredAlbums = await _favoritesOfType("album");
    final starredArtists = await _favoritesOfType("artist");
    final names = _artistNames(rows).toList()..sort(_compareNames);
    final groups = <String, List<ArtistID3Model>>{};
    for (final name in names) {
      final artistId = localArtistId(name);
      final model = _artistModel(
        name,
        rows,
        albums,
        starredAlbums,
        starredArtists[artistId],
      );
      groups.putIfAbsent(_indexKey(name), () => []).add(model);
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
    final rows = await _indexedRows();
    final groups = _albumRows(rows);
    final starredSongs = await _favoritesOfType("song");
    final starredAlbums = await _favoritesOfType("album");
    final starredArtists = await _favoritesOfType("artist");
    final target = normalize(query);

    bool matches(String? value) =>
        target.isEmpty || (value != null && normalize(value).contains(target));

    final filteredSongs =
        rows
            .where(
              (row) =>
                  matches(row.title) ||
                  matches(row.artist) ||
                  matches(row.album),
            )
            .toList()
          ..sort((a, b) => _compareNames(a.title ?? "", b.title ?? ""));
    final songs = filteredSongs
        .map((row) => _withStarred(_child(row), starredSongs[row.uuid]))
        .toList();

    final filteredAlbums =
        groups.entries
            .where((entry) => matches(entry.value.first.album))
            .toList()
          ..sort(
            (a, b) => _compareNames(
              a.value.first.album ?? "",
              b.value.first.album ?? "",
            ),
          );
    final albums = filteredAlbums
        .map(
          (entry) => _albumModel(
            entry.value,
            _coverSource(entry.value),
            starredAlbums[entry.key],
            withSongs: false,
          ),
        )
        .toList();

    final artistNames = onlyAlbumArtists == true
        ? {
            for (final row in rows)
              if (row.albumArtist != null && row.albumArtist!.isNotEmpty)
                row.albumArtist!,
          }
        : _artistNames(rows);
    final filteredArtists = artistNames.where(matches).toList()
      ..sort(_compareNames);
    final artists = [
      for (final name in filteredArtists)
        _artistModel(
          name,
          rows,
          groups,
          starredAlbums,
          starredArtists[localArtistId(name)],
        ),
    ];

    return Result.ok(
      SearchResult3Model(
        song: _page(songs, songCount ?? 20, songOffset ?? 0),
        album: _page(albums, albumCount ?? 20, albumOffset ?? 0),
        artist: _page(artists, artistCount ?? 20, artistOffset ?? 0),
      ),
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
    final rows = await _indexedRows();
    final groups = _albumRows(rows);
    final starredAlbums = await _favoritesOfType("album");
    final seedValue = seed ?? "crossonic";

    DateTime scannedAt(List<LocalSongsTableData> albumRows) => albumRows
        .map((row) => row.scannedAt)
        .reduce((a, b) => a.isAfter(b) ? a : b);

    int? yearOf(List<LocalSongsTableData> albumRows) {
      int? year;
      for (final row in albumRows) {
        final value = row.year;
        if (value == null) continue;
        if (year == null || value < year) year = value;
      }
      return year == 0 ? null : year;
    }

    var entries = groups.entries.toList();

    switch (type) {
      case AlbumListType.byYear:
        entries = entries.where((entry) {
          final year = yearOf(entry.value);
          if (year == null) return false;
          if (fromYear != null && year < fromYear) return false;
          if (toYear != null && year > toYear) return false;
          return true;
        }).toList();
        break;
      case AlbumListType.byGenre:
        final target = genre == null ? null : normalize(genre);
        entries = entries.where((entry) {
          if (target == null) return true;
          final value = _mostCommonGenre(entry.value);
          return value != null && normalize(value) == target;
        }).toList();
        break;
      case AlbumListType.starred:
        entries = entries
            .where((entry) => starredAlbums.containsKey(entry.key))
            .toList();
        break;
      case AlbumListType.alphabeticalByName:
      case AlbumListType.alphabeticalByArtist:
      case AlbumListType.newest:
      case AlbumListType.recent:
      case AlbumListType.highest:
      case AlbumListType.frequent:
      case AlbumListType.random:
        break;
    }

    int compare(
      MapEntry<String, List<LocalSongsTableData>> a,
      MapEntry<String, List<LocalSongsTableData>> b,
    ) {
      final aArtist = _albumArtistOf(a.value.first);
      final bArtist = _albumArtistOf(b.value.first);
      final aName = a.value.first.album ?? "";
      final bName = b.value.first.album ?? "";
      switch (type) {
        case AlbumListType.alphabeticalByName:
          return _compareNames(aName, bName);
        case AlbumListType.alphabeticalByArtist:
          final byArtist = _compareNames(aArtist, bArtist);
          return byArtist != 0 ? byArtist : _compareNames(aName, bName);
        case AlbumListType.newest:
        case AlbumListType.recent:
          return scannedAt(b.value).compareTo(scannedAt(a.value));
        case AlbumListType.highest:
          return _compareNullableInt(yearOf(b.value), yearOf(a.value));
        case AlbumListType.frequent:
        case AlbumListType.random:
          return _seededKey(
            seedValue,
            a.key,
          ).compareTo(_seededKey(seedValue, b.key));
        case AlbumListType.starred:
          final aStar = starredAlbums[a.key]!;
          final bStar = starredAlbums[b.key]!;
          return bStar.compareTo(aStar);
        case AlbumListType.byYear:
          return _compareNullableInt(yearOf(b.value), yearOf(a.value));
        case AlbumListType.byGenre:
          return _compareNames(aName, bName);
      }
    }

    entries.sort(compare);
    final paged = _page(entries, size ?? 10, offset ?? 0);
    final albums = paged
        .map(
          (entry) => _albumModel(
            entry.value,
            _coverSource(entry.value),
            starredAlbums[entry.key],
            withSongs: false,
          ),
        )
        .toList();

    return Result.ok(AlbumList2Model(album: albums));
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
    final rawId = scopeRawId(id);
    final rows = await _indexedRows();
    String? name;
    for (final candidate in _artistCandidates(rows)) {
      if (localArtistId(candidate) == rawId) {
        name = candidate;
        break;
      }
    }
    if (name == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown artist: $id"),
      );
    }
    final albums = _albumRows(rows);
    final starredAlbums = await _favoritesOfType("album");
    final starredArtists = await _favoritesOfType("artist");
    return Result.ok(
      _artistModel(name, rows, albums, starredAlbums, starredArtists[rawId]),
    );
  }

  @override
  Future<Result<AppearsOnModel>> getAppearsOn(
    Connection con,
    String artistId, {
    List<int> musicFolderIds = const [],
  }) async {
    final rawId = scopeRawId(artistId);
    final rows = await _indexedRows();
    final starredAlbums = await _favoritesOfType("album");
    final groups = _albumRows(rows);
    final entries =
        groups.entries.where((entry) {
          if (localArtistId(_albumArtistOf(entry.value.first)) == rawId) {
            return false;
          }
          return entry.value.any(
            (row) => localArtistId(row.artist ?? "") == rawId,
          );
        }).toList()..sort(
          (a, b) => _compareNames(
            a.value.first.album ?? "",
            b.value.first.album ?? "",
          ),
        );
    return Result.ok(
      AppearsOnModel(
        album: [
          for (final entry in entries)
            _albumModel(
              entry.value,
              _coverSource(entry.value),
              starredAlbums[entry.key],
              withSongs: false,
            ),
        ],
      ),
    );
  }

  @override
  Future<Result<AlbumVersionsModel>> getAlternateAlbumVersions(
    Connection con,
    String albumId, {
    List<int> musicFolderIds = const [],
  }) async {
    final rawId = scopeRawId(albumId);
    final rows = await _indexedRows();
    final starredAlbums = await _favoritesOfType("album");
    final groups = _albumRows(rows);
    final current = groups[rawId];
    if (current == null) return Result.ok(AlbumVersionsModel(album: const []));
    final name = _normalizedAlbumName(current.first.album ?? "");
    final albumArtist = _albumArtistOf(current.first);
    final entries =
        groups.entries.where((entry) {
          if (entry.key == rawId) return false;
          if (_normalizedAlbumName(entry.value.first.album ?? "") != name) {
            return false;
          }
          return _albumArtistOf(entry.value.first) != albumArtist;
        }).toList()..sort(
          (a, b) => _compareNames(
            _albumArtistOf(a.value.first),
            _albumArtistOf(b.value.first),
          ),
        );
    return Result.ok(
      AlbumVersionsModel(
        album: [
          for (final entry in entries)
            _albumModel(
              entry.value,
              _coverSource(entry.value),
              starredAlbums[entry.key],
              withSongs: false,
            ),
        ],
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
    final rawId = scopeRawId(id);
    final rows = await _indexedRows();
    final albumRows = _albumRows(rows)[rawId];
    if (albumRows == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown album: $id"),
      );
    }
    final starredAlbums = await _favoritesOfType("album");
    return Result.ok(
      _albumModel(albumRows, _coverSource(albumRows), starredAlbums[rawId]),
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
    return const Result.ok(null);
  }

  @override
  Future<Result<Starred2Model>> getStarred2(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) async {
    final rows = await _indexedRows();
    final groups = _albumRows(rows);
    final starredSongs = await _favoritesOfType("song");
    final starredAlbums = await _favoritesOfType("album");
    final starredArtists = await _favoritesOfType("artist");
    final songs = <ChildModel>[];
    for (final row in rows) {
      final starred = starredSongs[row.uuid];
      if (starred != null) songs.add(_child(row, starred: starred));
    }
    songs.sort((a, b) => _compareNames(a.title, b.title));
    final albums = <AlbumID3Model>[];
    for (final entry in groups.entries) {
      final starred = starredAlbums[entry.key];
      if (starred != null) {
        albums.add(
          _albumModel(
            entry.value,
            _coverSource(entry.value),
            starred,
            withSongs: false,
          ),
        );
      }
    }
    albums.sort((a, b) => _compareNames(a.name, b.name));
    final artists = <ArtistID3Model>[];
    for (final name in _artistCandidates(rows)) {
      final starred = starredArtists[localArtistId(name)];
      if (starred != null) {
        artists.add(_artistModel(name, rows, groups, starredAlbums, starred));
      }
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
    final rows = await _indexedRows();
    final target = genre == null ? null : normalize(genre);
    final seedValue = seed ?? "crossonic";
    final filtered =
        rows.where((row) {
          if (target != null) {
            if (row.genre == null || normalize(row.genre!) != target) {
              return false;
            }
          }
          if (fromYear != null && (row.year == null || row.year! < fromYear)) {
            return false;
          }
          if (toYear != null && (row.year == null || row.year! > toYear)) {
            return false;
          }
          return true;
        }).toList()..sort(
          (a, b) => _seededKey(
            seedValue,
            a.uuid,
          ).compareTo(_seededKey(seedValue, b.uuid)),
        );
    final songs = _children(filtered).toList();
    return Result.ok(
      RandomSongsModel(song: _page(songs, size ?? 10, offset ?? 0).toList()),
    );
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
    final rows = await _indexedRows();
    return Result.ok(
      MusicFoldersModel(
        musicFolder: [
          MusicFolderModel(
            id: 1,
            name: library.libraryLabel,
            songCount: rows.length,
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
