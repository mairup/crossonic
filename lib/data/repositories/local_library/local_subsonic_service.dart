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
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:uuid/uuid.dart';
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
  LocalCoverReader? covers;

  LocalSubsonicService({
    required this.database,
    required this.library,
  });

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

  String? _safLyricsFolder;
  DateTime? _safLyricsScanStart;
  Map<String, String>? _safLyricsByPath;

  Future<String?> _resolveSafLyricsUri(String treeUri, String lrcRelPath) async {
    final key = lrcRelPath.replaceAll("\\", "/").toLowerCase();
    if (_safLyricsByPath == null ||
        _safLyricsFolder != treeUri ||
        _safLyricsScanStart != library.scanStart) {
      final entries = await library.saf.listTree(treeUri);
      final map = <String, String>{};
      for (final entry in entries) {
        final normalized = entry.relativePath.replaceAll("\\", "/");
        if (normalized.toLowerCase().endsWith(".lrc")) {
          map[normalized.toLowerCase()] = entry.documentUri;
        }
      }
      _safLyricsFolder = treeUri;
      _safLyricsScanStart = library.scanStart;
      _safLyricsByPath = map;
    }
    return _safLyricsByPath![key];
  }

  Future<String?> _lyricsText(LocalSongsTableData row) async {
    final folder = library.folder;
    final source = treeSourceFor(folder, saf: library.saf);
    if (source == null) return null;
    final lrcRelPath = _replaceExtension(row.path, ".lrc");
    final contentUri = row.contentUri;
    final isSaf = folder != null && isSafTreeUri(folder);
    String? docUri;
    if (isSaf) {
      try {
        docUri = await _resolveSafLyricsUri(folder, lrcRelPath);
      } on Object {
        docUri = null;
      }
      if (docUri == null) return null;
    } else if (contentUri != null && contentUri.isNotEmpty) {
      docUri = _replaceExtension(contentUri, ".lrc");
    }
    final entry = LocalTreeEntry(
      relativePath: lrcRelPath,
      documentUri: docUri,
      lastModified: row.lastModified,
      size: 0,
      isTemporary: docUri != null && docUri.isNotEmpty,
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
    final timestampPattern = RegExp(r"\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]");
    final offsetPattern = RegExp(
      r"^\[offset:\s*([+-]?\d+)\s*\]$",
      caseSensitive: false,
    );
    final metadataPattern = RegExp(r"^\[[a-zA-Z][a-zA-Z0-9_-]*:[^\]]*\]$");

    var offsetMs = 0.0;
    final parsed = <StructuredLyricsLine>[];

    double matchMs(RegExpMatch match) {
      final minutes = int.parse(match.group(1)!);
      final seconds = int.parse(match.group(2)!);
      final fraction = match.group(3);
      final millis = fraction == null
          ? 0
          : int.parse(fraction.padRight(3, "0").substring(0, 3));
      return ((minutes * 60 + seconds) * 1000 + millis).toDouble();
    }

    for (final raw in rawLines) {
      final text = raw.endsWith("\r") ? raw.substring(0, raw.length - 1) : raw;
      final trimmed = text.trim();

      final offsetMatch = offsetPattern.firstMatch(trimmed);
      if (offsetMatch != null) {
        offsetMs = double.parse(offsetMatch.group(1)!);
        continue;
      }

      final matches = timestampPattern.allMatches(text).toList();
      if (matches.isEmpty) {
        if (metadataPattern.hasMatch(trimmed)) continue;
        parsed.add((value: text, start: null));
        continue;
      }

      // Group consecutive timestamps with no lyric text between them (chorus
      // form `[t1][t2]Text`), and split whenever text sits between timestamps
      // (`[t1]First [t2]Second`).
      final pendingStarts = <double>[];
      for (var i = 0; i < matches.length; i++) {
        pendingStarts.add(matchMs(matches[i]));
        final segEnd = i + 1 < matches.length
            ? matches[i + 1].start
            : text.length;
        final segment = text.substring(matches[i].end, segEnd);
        final isLast = i + 1 == matches.length;
        if (isLast || segment.trim().isNotEmpty) {
          final cueText = isLast ? segment.trimLeft() : segment.trim();
          for (final start in pendingStarts) {
            parsed.add((value: cueText, start: start));
          }
          pendingStarts.clear();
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

  Map<String, List<MapEntry<String, List<LocalSongsTableData>>>>
  _albumsByArtistId(Map<String, List<LocalSongsTableData>> albums) {
    final grouped =
        <String, List<MapEntry<String, List<LocalSongsTableData>>>>{};
    for (final entry in albums.entries) {
      final albumArtist = _albumArtistOf(entry.value.first);
      if (albumArtist.isEmpty) continue;
      grouped.putIfAbsent(localArtistId(albumArtist), () => []).add(entry);
    }
    return grouped;
  }

  String? _coverSource(Iterable<LocalSongsTableData> rows) {
    String? fallback;
    for (final row in rows) {
      if (!row.hasCover) continue;
      if (row.coverId != null) return row.coverId;
      fallback ??= row.uuid;
    }
    return fallback;
  }

  int? _albumYear(Iterable<LocalSongsTableData> rows) {
    int? year;
    for (final row in rows) {
      final value = row.year;
      if (value == null || value <= 0) continue;
      if (year == null || value < year) year = value;
    }
    return year;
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

  AlbumID3Model _albumModel(
    List<LocalSongsTableData> rows,
    String? coverSource,
    DateTime? starredDate, {
    bool withSongs = true,
    Map<String, DateTime> starredSongs = const {},
  }) {
    final first = rows.first;
    final album = first.album ?? "";
    final albumArtist = _albumArtistOf(first);
    final albumId = localAlbumId(album, albumArtist);
    final List<ChildModel>? songs;
    final int duration;
    if (withSongs) {
      songs = _children(
        rows.toList()..sort(_compareTracks),
        starredSongs: starredSongs,
      );
      duration = songs.fold<int>(0, (sum, song) => sum + (song.duration ?? 0));
    } else {
      songs = null;
      duration = rows.fold<int>(
        0,
        (sum, row) =>
            sum + (row.durationMs == null ? 0 : (row.durationMs! + 500) ~/ 1000),
      );
    }
    final created = rows
        .map((row) => row.scannedAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    return AlbumID3Model(
      id: albumId,
      name: album,
      version: null,
      artist: albumArtist.isEmpty ? null : albumArtist,
      artistId: albumArtist.isEmpty ? null : localArtistId(albumArtist),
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
      displayArtist: albumArtist.isEmpty ? null : albumArtist,
      releaseTypes: null,
      moods: null,
      sortName: null,
      originalReleaseDate: null,
      releaseDate: null,
      isCompilation: null,
      explicitStatus: null,
      discTitles: null,
      song: songs,
    );
  }

  Map<String, String> _artistNamesById(
    Iterable<LocalSongsTableData> rows, {
    bool onlyAlbumArtists = false,
  }) {
    final byId = <String, String>{};
    void add(String? name) {
      if (name == null || name.isEmpty) return;
      byId.putIfAbsent(localArtistId(name), () => name);
    }

    for (final row in rows) {
      if (onlyAlbumArtists) {
        add(row.albumArtist);
      } else {
        add(row.artist);
        for (final name in row.artists) {
          add(name);
        }
        add(row.albumArtist);
      }
    }
    return byId;
  }

  ArtistID3Model _artistModel(
    String id,
    String name,
    List<MapEntry<String, List<LocalSongsTableData>>> ownedEntries,
    Map<String, DateTime> starredAlbums,
    DateTime? starred,
  ) {
    final owned = ownedEntries.toList()
      ..sort(
        (a, b) => (a.value.first.album ?? "").toLowerCase().compareTo(
          (b.value.first.album ?? "").toLowerCase(),
        ),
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
      id: id,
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
    final rawId =
        playlistId == null ? const Uuid().v4() : scopeRawId(playlistId);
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
    final starredSongs = await _favoritesOfType("song");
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
          final aYear = a.year != null && a.year! > 0 ? a.year : null;
          final bYear = b.year != null && b.year! > 0 ? b.year : null;
          return _compareNullable(aYear, bYear, desc: orderDesc);
        case SongsSortMode.added:
          final result = a.scannedAt.compareTo(b.scannedAt);
          return orderDesc ? -result : result;
        case SongsSortMode.starred:
          return _compareNullable(
            starredSongs[a.uuid],
            starredSongs[b.uuid],
            desc: orderDesc,
          );
        case SongsSortMode.random:
          final aKey = _seededKey(seedValue, a.uuid);
          final bKey = _seededKey(seedValue, b.uuid);
          final result = aKey.compareTo(bKey);
          return orderDesc ? -result : result;
        case SongsSortMode.title:
        case SongsSortMode.lastPlayed:
        case SongsSortMode.playCount:
        case SongsSortMode.bpm:
        case null:
          final result = _compareNames(a.title ?? "", b.title ?? "");
          return orderDesc ? -result : result;
      }
    }

    filtered.sort((a, b) {
      final result = compare(a, b);
      if (result != 0) return result;
      return a.uuid.compareTo(b.uuid);
    });
    final songs = _children(filtered, starredSongs: starredSongs);

    return Result.ok(
      SongsModel(song: _page(songs, count ?? 10, offset ?? 0).toList()),
    );
  }

  @override
  Future<Result<SongsModel>> getSongsByGenre(
    Connection con,
    String genre, {
    int? count,
    int? offset,
    List<int> musicFolderIds = const [],
  }) async {
    final rows = await _indexedRows();
    final starredSongs = await _favoritesOfType("song");
    final target = normalize(genre);
    final filtered =
        rows
            .where(
              (row) => row.genre != null && normalize(row.genre!) == target,
            )
            .toList()
          ..sort((a, b) => _compareNames(a.title ?? "", b.title ?? ""));
    final songs = _children(filtered, starredSongs: starredSongs);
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
    // The local source has no stats endpoint, so a scrobble to it is a no-op.
    // The Scrobbler owns the scrobble queue and deletes rows after a
    // successful flush, so writing a queue row here duplicated the queue
    // owner's row for every local play.
    return const Result.ok(null);
  }

  @override
  Future<Result<ListenBrainzConfigModel>> getListenBrainzConfig(
    Connection con,
  ) async => const Result.error(
    SubsonicException(SubsonicErrorCode.generic, "Not supported locally"),
  );

  @override
  Future<Result<ListenBrainzConfigModel>> connectListenBrainz(
    Connection con,
    String token,
  ) async => const Result.error(
    SubsonicException(SubsonicErrorCode.generic, "Not supported locally"),
  );

  @override
  Future<Result<ListenBrainzConfigModel>> updateListenBrainzConfig(
    Connection con, {
    bool? scrobble,
    bool? syncFeedback,
  }) async => const Result.error(
    SubsonicException(SubsonicErrorCode.generic, "Not supported locally"),
  );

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
    final albumsByArtist = _albumsByArtistId(albums);
    final starredAlbums = await _favoritesOfType("album");
    final starredArtists = await _favoritesOfType("artist");
    final artists = _artistNamesById(rows).entries.toList()
      ..sort((a, b) => _compareNames(a.value, b.value));
    final groups = <String, List<ArtistID3Model>>{};
    for (final entry in artists) {
      final model = _artistModel(
        entry.key,
        entry.value,
        albumsByArtist[entry.key] ?? const [],
        starredAlbums,
        starredArtists[entry.key],
      );
      groups.putIfAbsent(_indexKey(entry.value), () => []).add(model);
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
    final albumsByArtist = _albumsByArtistId(groups);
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
    final songs = _children(
      _page(filteredSongs, songCount ?? 20, songOffset ?? 0),
      starredSongs: starredSongs,
    );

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
    final albums = _page(filteredAlbums, albumCount ?? 20, albumOffset ?? 0)
        .map(
          (entry) => _albumModel(
            entry.value,
            _coverSource(entry.value),
            starredAlbums[entry.key],
            withSongs: false,
          ),
        )
        .toList();

    final artistsById = _artistNamesById(
      rows,
      onlyAlbumArtists: onlyAlbumArtists == true,
    );
    final filteredArtists =
        artistsById.entries.where((entry) => matches(entry.value)).toList()
          ..sort((a, b) => _compareNames(a.value, b.value));
    final artists = [
      for (final entry in _page(
        filteredArtists,
        artistCount ?? 20,
        artistOffset ?? 0,
      ))
        _artistModel(
          entry.key,
          entry.value,
          albumsByArtist[entry.key] ?? const [],
          starredAlbums,
          starredArtists[entry.key],
        ),
    ];

    return Result.ok(
      SearchResult3Model(
        song: songs,
        album: albums,
        artist: artists,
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

    final byYearDesc = fromYear != null && toYear != null && fromYear > toYear;
    final minYear = fromYear != null && toYear != null
        ? (fromYear < toYear ? fromYear : toYear)
        : fromYear;
    final maxYear = fromYear != null && toYear != null
        ? (fromYear > toYear ? fromYear : toYear)
        : toYear;

    var entries = groups.entries.toList();

    switch (type) {
      case AlbumListType.byYear:
        entries = entries.where((entry) {
          final year = _albumYear(entry.value);
          if (year == null) return false;
          if (minYear != null && year < minYear) return false;
          if (maxYear != null && year > maxYear) return false;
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
          final byYear = _compareNullable(
            _albumYear(a.value),
            _albumYear(b.value),
            desc: true,
          );
          return byYear != 0 ? byYear : _compareNames(aName, bName);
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
          final byYear = _compareNullable(
            _albumYear(a.value),
            _albumYear(b.value),
            desc: byYearDesc,
          );
          return byYear != 0 ? byYear : _compareNames(aName, bName);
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
    final name = _artistNamesById(rows)[rawId];
    if (name == null) {
      return Result.error(
        SubsonicException(SubsonicErrorCode.notFound, "Unknown artist: $id"),
      );
    }
    final albums = _albumRows(rows);
    final albumsByArtist = _albumsByArtistId(albums);
    final starredAlbums = await _favoritesOfType("album");
    final starredArtists = await _favoritesOfType("artist");
    return Result.ok(
      _artistModel(
        rawId,
        name,
        albumsByArtist[rawId] ?? const [],
        starredAlbums,
        starredArtists[rawId],
      ),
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
          final albumArtist = _albumArtistOf(entry.value.first);
          if (albumArtist.isNotEmpty && localArtistId(albumArtist) == rawId) {
            return false;
          }
          return entry.value.any(
            (row) =>
                (row.artist != null &&
                    row.artist!.isNotEmpty &&
                    localArtistId(row.artist!) == rawId) ||
                row.artists.any(
                  (name) => name.isNotEmpty && localArtistId(name) == rawId,
                ),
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
    final starredSongs = await _favoritesOfType("song");
    return Result.ok(
      _albumModel(
        albumRows,
        _coverSource(albumRows),
        starredAlbums[rawId],
        starredSongs: starredSongs,
      ),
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
    final albumsByArtist = _albumsByArtistId(groups);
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
    for (final entry in _artistNamesById(rows).entries) {
      final starred = starredArtists[entry.key];
      if (starred != null) {
        artists.add(
          _artistModel(
            entry.key,
            entry.value,
            albumsByArtist[entry.key] ?? const [],
            starredAlbums,
            starred,
          ),
        );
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
    final starredSongs = await _favoritesOfType("song");
    final target = genre == null ? null : normalize(genre);
    final seedValue = seed ?? "crossonic";
    final keyed = [
      for (final row in rows)
        if ((target == null ||
                (row.genre != null && normalize(row.genre!) == target)) &&
            (fromYear == null || (row.year != null && row.year! >= fromYear)) &&
            (toYear == null || (row.year != null && row.year! <= toYear)))
          (key: _seededKey(seedValue, row.uuid), row: row),
    ]..sort((a, b) => a.key.compareTo(b.key));
    final pageRows = _page(
      keyed,
      size ?? 10,
      offset ?? 0,
    ).map((entry) => entry.row);
    return Result.ok(
      RandomSongsModel(
        song: _children(pageRows, starredSongs: starredSongs),
      ),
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
