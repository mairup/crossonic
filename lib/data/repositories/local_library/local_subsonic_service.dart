/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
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

  Result<T> _notImplemented<T>() => const Result.error(
    SubsonicException(SubsonicErrorCode.notFound, "not implemented yet"),
  );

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
    final artistAlbums =
        albums.entries
            .where((entry) => _albumArtistOf(entry.value.first) == name)
            .map(
              (entry) => _albumModel(
                entry.value,
                _coverSource(entry.value),
                starredAlbums[entry.key],
                withSongs: false,
              ),
            )
            .toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
    String? cover;
    for (final row in rows) {
      if (row.hasCover &&
          (row.artist == name ||
              row.artists.contains(name) ||
              row.albumArtist == name)) {
        cover = row.uuid;
        break;
      }
    }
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
  }) async => _notImplemented();

  @override
  Future<Result<void>> setPlaylistCover(
    Connection con,
    String id,
    String mime,
    Uint8List cover,
  ) async => _notImplemented();

  @override
  Future<Result<PlaylistsModel>> getPlaylists(Connection con) async =>
      _notImplemented();

  @override
  Future<Result<PlaylistModel>> getPlaylist(Connection con, String id) async =>
      _notImplemented();

  @override
  Future<Result<void>> deletePlaylist(Connection con, String id) async =>
      _notImplemented();

  @override
  Future<Result<PlaylistModel?>> createPlaylist(
    Connection con, {
    String? playlistId,
    String? playlistName,
    Iterable<String> songIds = const [],
  }) async => _notImplemented();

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
  ) async => _notImplemented();

  @override
  Future<Result<LyricsListModel>> getLyricsBySongId(
    Connection con,
    String id,
  ) async => _notImplemented();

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
  ) async => _notImplemented();

  @override
  Future<Result<ListenBrainzConfigModel>> getListenBrainzConfig(
    Connection con,
  ) async => _notImplemented();

  @override
  Future<Result<ListenBrainzConfigModel>> connectListenBrainz(
    Connection con,
    String token,
  ) async => _notImplemented();

  @override
  Future<Result<ListenBrainzConfigModel>> updateListenBrainzConfig(
    Connection con, {
    bool? scrobble,
    bool? syncFeedback,
  }) async => _notImplemented();

  @override
  Future<Result<ScanStatusModel>> startScan(
    Connection con, {
    bool fullScan = false,
  }) async => _notImplemented();

  @override
  Future<Result<ScanStatusModel>> getScanStatus(Connection con) async =>
      _notImplemented();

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
  }) async => _notImplemented();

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
  }) async => _notImplemented();

  @override
  Future<Result<void>> unstar(
    Connection con, {
    Iterable<String> ids = const [],
    Iterable<String> albumIds = const [],
    Iterable<String> artistIds = const [],
  }) async => _notImplemented();

  @override
  Future<Result<Starred2Model>> getStarred2(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) async => _notImplemented();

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
