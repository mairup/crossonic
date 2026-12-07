/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math';

import 'package:collection/collection.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/album_info.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist_info.dart';
import 'package:crossonic/data/repositories/subsonic/models/genre.dart';
import 'package:crossonic/data/repositories/subsonic/models/listenbrainz_config.dart';
import 'package:crossonic/data/repositories/subsonic/models/lyrics.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/exceptions.dart';
import 'package:crossonic/data/services/opensubsonic/models/albumid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artistid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/random_songs_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';

enum AlbumsSortMode {
  random,
  recentlyAdded,
  highestRated,
  frequentlyPlayed,
  recentlyPlayed,
  alphabetical,
  starred,
}

/// The OpenSubsonic album list type a home/albums [AlbumsSortMode] reads
/// with. Shared by [SubsonicRepository.getAlbums] and the merged home
/// reads, so the two can never drift apart.
AlbumListType albumListTypeFor(AlbumsSortMode mode) => switch (mode) {
  AlbumsSortMode.random => AlbumListType.random,
  AlbumsSortMode.recentlyAdded => AlbumListType.newest,
  AlbumsSortMode.highestRated => AlbumListType.highest,
  AlbumsSortMode.frequentlyPlayed => AlbumListType.frequent,
  AlbumsSortMode.recentlyPlayed => AlbumListType.recent,
  AlbumsSortMode.alphabetical => AlbumListType.alphabeticalByName,
  AlbumsSortMode.starred => AlbumListType.starred,
};

typedef SearchResult = ({
  Iterable<Song> songs,
  Iterable<Album> albums,
  Iterable<Artist> artists,
});

typedef ScanStatus = ({
  bool scanning,
  int? scanned,
  bool? isFullScan,
  DateTime? scanStart,
  DateTime? lastScan,
});

class SubsonicRepository {
  final AuthRepository _auth;
  final SubsonicService _service;
  final FavoritesRepository _favorites;
  final SongRepository _songs;
  final MusicFoldersRepository _musicFolders;

  /// The budget for one server leg of a concurrent fan-out — the merged home
  /// reads in MultiSourceLibrary and [rescanServers]: the connect+response
  /// time a single server is allowed before the read gives up on it and
  /// returns everything else. Independent of the general HTTP client timeout
  /// (15 s) in SubsonicService, so one unreachable server cannot stall the
  /// home for the full timeout.
  static const Duration serverLegBudget = Duration(seconds: 5);

  /// The support of the active server; existing view code depends on it.
  ServerSupport get supports => supportsFor(null);

  ServerSupport supportsFor(String? serverId) =>
      ServerSupport(features: _auth.featuresFor(_resolveServerId(serverId)));

  /// The server an unscoped ([serverId] == null) call talks to: the active
  /// one, so single-server behavior is unchanged.
  String _resolveServerId(String? serverId) => serverId ?? _activeServerId();

  String _activeServerId() {
    final id = _auth.activeServerId;
    if (id == null) throw UnauthenticatedException();
    return id;
  }

  /// The server owning an (already namespaced) entity id.
  String _serverOf(String id) => scopeServerId(id) ?? _activeServerId();

  Connection _con(String serverId) => _auth.connectionFor(serverId);

  List<int> _mFolderIds(String serverId) {
    if (!supportsFor(serverId).musicFolders) return const [];
    return _musicFolders.selectedFor(serverId).toList();
  }

  Future<List<Song>> _songsFor(
    Iterable<ChildModel>? children,
    String serverId,
  ) async {
    final songs = await _songs.songsFromChildModels(
      children ?? const [],
      serverId: serverId,
    );
    return songs.toList();
  }

  Iterable<Album> _albumsFor(
    Iterable<AlbumID3Model>? albums,
    String serverId,
  ) =>
      (albums ?? []).map((a) => Album.fromAlbumID3Model(a, serverId: serverId));

  Iterable<Artist> _artistsFor(
    Iterable<ArtistID3Model>? artists,
    String serverId,
  ) => (artists ?? []).map(
    (a) => Artist.fromArtistID3Model(a, serverId: serverId),
  );

  SubsonicRepository({
    required AuthRepository authRepository,
    required SubsonicService subsonicService,
    required FavoritesRepository favoritesRepository,
    required SongRepository songRepository,
    required MusicFoldersRepository musicFoldersRepository,
  }) : _auth = authRepository,
       _service = subsonicService,
       _favorites = favoritesRepository,
       _songs = songRepository,
       _musicFolders = musicFoldersRepository;

  Future<Result<Lyrics?>> getLyricsLines(Song song, {String? serverId}) async {
    final server = serverId ?? _serverOf(song.id);
    if (!supportsFor(server).songLyricsById) {
      final result = await _service.getLyrics(
        _con(server),
        song.displayArtist,
        song.title,
      );
      switch (result) {
        case Ok():
          return Result.ok(Lyrics.fromLyricsModel(result.value));
        case Err():
      }
      if (result.error is SubsonicException) {
        final e = result.error as SubsonicException;
        if (e.code == SubsonicErrorCode.notFound) {
          return const Result.ok(null);
        }
      }
      return Result.error(result.error);
    }

    final result = await _service.getLyricsBySongId(
      _con(server),
      scopeRawId(song.id),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    final lyrics = result.value.structuredLyrics?.firstOrNull;
    if (lyrics == null || lyrics.line == null || lyrics.line!.isEmpty) {
      return const Result.ok(null);
    }
    return Result.ok(Lyrics.fromStructuredLyrics(lyrics));
  }

  Future<Result<Iterable<Album>>> getAlbumsByGenre(
    String genre,
    int count, [
    int offset = 0,
    String? serverId,
  ]) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getAlbumList2(
      _con(server),
      AlbumListType.byGenre,
      genre: genre,
      size: count,
      offset: offset,
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateAlbumFavorites(result.value.album, server);
    return Result.ok(_albumsFor(result.value.album, server));
  }

  Future<Result<List<Song>>> getSongs({
    String? search,
    bool onlyFavorites = false,
    int? minBpm,
    int? maxBpm,
    int? fromYear,
    int? toYear,
    List<String> genres = const [],
    List<String> artistIds = const [],
    List<String> albumIds = const [],
    SongsSortMode? sort,
    bool orderDesc = false,
    String? seed,
    int? count,
    int? offset,
    String? serverId,
  }) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getSongs(
      _con(server),
      search: search,
      starred: onlyFavorites,
      minBpm: minBpm,
      maxBpm: maxBpm,
      fromYear: fromYear,
      toYear: toYear,
      genres: genres,
      artistIds: artistIds,
      albumIds: albumIds,
      orderBy: sort,
      orderDesc: orderDesc,
      seed: seed,
      count: count,
      offset: offset,
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(await _songsFor(result.value.song, server));
  }

  Future<Result<List<Song>>> getSongsByGenre(
    String genre, {
    int? count,
    int? offset,
    String? serverId,
  }) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getSongsByGenre(
      _con(server),
      genre,
      count: count,
      offset: offset,
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(await _songsFor(result.value.song, server));
  }

  Future<Result<List<Genre>>> getGenres({String? serverId}) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getGenres(
      _con(server),
      musicFolderIds: supportsFor(server).getGenresMusicFolderIds
          ? _mFolderIds(server)
          : const [],
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(
      (result.value.genre ?? []).map((g) => Genre.fromGenreModel(g)).toList(),
    );
  }

  Future<Result<ListenBrainzConfig>> connectListenBrainz(
    String token, {
    String? serverId,
  }) async {
    final result = await _service.connectListenBrainz(
      _con(_resolveServerId(serverId)),
      token,
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(
      ListenBrainzConfig.fromListenBrainzConfigModel(result.value),
    );
  }

  Future<Result<ListenBrainzConfig>> updateListenBrainzConfig({
    bool? scrobble,
    bool? syncFeedback,
    String? serverId,
  }) async {
    final result = await _service.updateListenBrainzConfig(
      _con(_resolveServerId(serverId)),
      scrobble: scrobble,
      syncFeedback: syncFeedback,
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(
      ListenBrainzConfig.fromListenBrainzConfigModel(result.value),
    );
  }

  Future<Result<ListenBrainzConfig>> disconnectListenBrainz({
    String? serverId,
  }) async {
    return connectListenBrainz("", serverId: serverId);
  }

  Future<Result<ListenBrainzConfig>> getListenBrainzConfig({
    String? serverId,
  }) async {
    final result = await _service.getListenBrainzConfig(
      _con(_resolveServerId(serverId)),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(
      ListenBrainzConfig.fromListenBrainzConfigModel(result.value),
    );
  }

  Future<Result<ScanStatus>> startScan({
    bool fullScan = false,
    String? serverId,
  }) async {
    final result = await _service.startScan(
      _con(_resolveServerId(serverId)),
      fullScan: fullScan,
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
        return Result.ok((
          scanning: result.value.scanning,
          scanned: result.value.count,
          isFullScan: result.value.isFullScan,
          lastScan: result.value.lastScan,
          scanStart: result.value.startTime,
        ));
    }
  }

  Future<Result<ScanStatus>> getScanStatus({String? serverId}) async {
    final result = await _service.getScanStatus(
      _con(_resolveServerId(serverId)),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
        return Result.ok((
          scanning: result.value.scanning,
          scanned: result.value.count,
          isFullScan: result.value.isFullScan,
          lastScan: result.value.lastScan,
          scanStart: result.value.startTime,
        ));
    }
  }

  /// Asks every registered real server to rescan its index.
  ///
  /// The local source is skipped (its scan is fingerprint-gated in
  /// [LocalLibrarySource.scanIfChanged]); servers that are not authenticated
  /// are skipped too. The server legs run CONCURRENTLY, each bounded by
  /// [budget] (default [serverLegBudget]): one unreachable server is
  /// reported as its own failed leg and never stalls or aborts the rest, so
  /// a dead host cannot gate the pull-to-refresh coordinator. Returns the
  /// number of servers a scan was actually started on.
  Future<int> rescanServers({Duration budget = serverLegBudget}) async {
    final legs = <Future<bool>>[];
    for (final server in _auth.servers) {
      if (server.isLocal || server.id == AuthRepository.localServerId) {
        continue;
      }
      if (!_auth.isServerAuthenticated(server.id)) continue;
      legs.add(_rescanServer(server.id, budget));
    }
    final started = await Future.wait(legs);
    return started.where((didStart) => didStart).length;
  }

  /// One server's rescan leg: the status check, then the start, each call
  /// bounded by [budget]. A leg that misses the budget or errors is this
  /// server's own failure — it is never thrown and never gates the others.
  Future<bool> _rescanServer(String serverId, Duration budget) async {
    try {
      final status = await getScanStatus(serverId: serverId).timeout(budget);
      switch (status) {
        case Err():
          return false; // an unreachable server is its own failed leg
        case Ok():
          if (status.value.scanning) {
            return false; // an in-flight scan is not stacked
          }
      }
      final result = await startScan(serverId: serverId).timeout(budget);
      return result is Ok;
    } catch (e, st) {
      Log.debug(
        "rescan leg failed for $serverId",
        e: e,
        st: st,
        tag: "SubsonicRepository",
      );
      return false;
    }
  }

  Future<Result<Iterable<Artist>>> getArtists({String? serverId}) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getArtists(
      _con(server),
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    final artistModels = (result.value.index ?? []).expand(
      (i) => (i.artist ?? <ArtistID3Model>[]),
    );
    _updateArtistFavorites(artistModels, server);
    return Result.ok(_artistsFor(artistModels, server));
  }

  Future<Result<Iterable<Song>>> getStarredSongs({String? serverId}) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getStarred2(
      _con(server),
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(await _songsFor(result.value.song, server));
  }

  Future<Result<Iterable<Artist>>> getStarredArtists({String? serverId}) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getStarred2(
      _con(server),
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateArtistFavorites(result.value.artist, server);
    return Result.ok(_artistsFor(result.value.artist, server));
  }

  Future<Result<SearchResult>> search(
    String query, {
    int? artistCount,
    int? artistOffset,
    int? albumCount,
    int? albumOffset,
    int? songCount,
    int? songOffset,
    String? serverId,
  }) async {
    final server = _resolveServerId(serverId);
    final result = await _service.search3(
      _con(server),
      query,
      artistCount: artistCount,
      artistOffset: artistOffset,
      albumCount: albumCount,
      albumOffset: albumOffset,
      songCount: songCount,
      songOffset: songOffset,
      onlyAlbumArtists: supportsFor(server).searchOnlyAlbumArtistsParam
          ? false
          : null,
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    final songs = await _songsFor(result.value.song, server);

    _updateArtistFavorites(result.value.artist, server);
    _updateAlbumFavorites(result.value.album, server);
    return Result.ok((
      songs: songs,
      albums: _albumsFor(result.value.album, server),
      artists: _artistsFor(result.value.artist, server),
    ));
  }

  Future<Result<Iterable<Album>>> getAlbums(
    AlbumsSortMode sort,
    int count, [
    int offset = 0,
    String? seed,
    String? serverId,
  ]) async {
    return getAlbumList(
      albumListTypeFor(sort),
      size: count,
      offset: offset,
      seed: seed,
      serverId: serverId,
    );
  }

  /// The album list by its OpenSubsonic type, so callers that already speak
  /// [AlbumListType] (like the merged home reads) do not have to round-trip
  /// through [AlbumsSortMode], which cannot express every type.
  Future<Result<Iterable<Album>>> getAlbumList(
    AlbumListType type, {
    int? size,
    int? offset,
    String? seed,
    String? serverId,
  }) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getAlbumList2(
      _con(server),
      type,
      size: size,
      offset: offset,
      seed: seed,
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateAlbumFavorites(result.value.album, server);
    return Result.ok(_albumsFor(result.value.album, server));
  }

  Future<Result<Iterable<Album>>> getAlbumsByYears(
    int fromYear,
    int toYear,
    int count, [
    int offset = 0,
    String? serverId,
  ]) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getAlbumList2(
      _con(server),
      AlbumListType.byYear,
      fromYear: fromYear,
      toYear: toYear,
      size: count,
      offset: offset,
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateAlbumFavorites(result.value.album, server);
    return Result.ok(_albumsFor(result.value.album, server));
  }

  Future<Result<ArtistInfo>> getArtistInfo(
    String id, {
    String? serverId,
  }) async {
    final server = _serverOf(id);
    final result = await _service.getArtistInfo2(_con(server), scopeRawId(id));
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(ArtistInfo.fromArtistInfo2Model(result.value));
  }

  Future<Result<Artist>> getArtist(String id, {String? serverId}) async {
    final server = _serverOf(id);
    final result = await _service.getArtist(_con(server), scopeRawId(id));
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateArtistFavorites([result.value], server);
    return Result.ok(Artist.fromArtistID3Model(result.value, serverId: server));
  }

  Future<Result<Iterable<Album>>> getAlternateAlbumVersions(
    String albumId, {
    String? serverId,
  }) async {
    final server = _serverOf(albumId);
    if (!supportsFor(server).getAlternateAlbumVersions) {
      return const Result.ok([]);
    }
    final result = await _service.getAlternateAlbumVersions(
      _con(server),
      scopeRawId(albumId),
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateAlbumFavorites(result.value.album, server);
    return Result.ok(_albumsFor(result.value.album, server));
  }

  Future<Result<Iterable<Album>>> getAppearsOn(
    String artistId, {
    String? serverId,
  }) async {
    final server = _serverOf(artistId);
    if (!supportsFor(server).appearsOn) {
      return const Result.ok([]);
    }
    final result = await _service.getAppearsOn(
      _con(server),
      scopeRawId(artistId),
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateAlbumFavorites(result.value.album, server);
    return Result.ok(_albumsFor(result.value.album, server));
  }

  Future<Result<Album>> getAlbum(String id, {String? serverId}) async {
    final server = _serverOf(id);
    final result = await _service.getAlbum(_con(server), scopeRawId(id));
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    _updateAlbumFavorites([result.value], server);
    final songs = await _songsFor(result.value.song, server);
    return Result.ok(
      Album.fromAlbumID3Model(result.value, songs: songs, serverId: server),
    );
  }

  /// Resolves a single song by id (song share link target).
  Future<Result<Song>> getSong(String id, {String? serverId}) async {
    final server = _serverOf(id);
    final result = await _service.getSong(_con(server), scopeRawId(id));
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(
      await _songs.songFromChildModel(result.value, serverId: server),
    );
  }

  Future<Result<AlbumInfo>> getAlbumInfo(String id, {String? serverId}) async {
    final server = _serverOf(id);
    final result = await _service.getAlbumInfo2(_con(server), scopeRawId(id));
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(AlbumInfo.fromAlbumInfoModel(result.value));
  }

  Future<Result<Iterable<Song>>> getRandomSongs({
    int? count,
    int? offset,
    String? seed,
    String? serverId,
  }) async {
    final server = _resolveServerId(serverId);
    final result = await _service.getRandomSongs(
      _con(server),
      size: count,
      offset: offset,
      seed: seed,
      musicFolderIds: _mFolderIds(server),
    );
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok<RandomSongsModel>():
    }
    return Result.ok(await _songsFor(result.value.song, server));
  }

  Uri getCoverUri(
    String id, {
    int? size,
    bool constantSalt = false,
    String? serverId,
  }) {
    return _service.getCoverUri(
      _con(_serverOf(id)),
      scopeRawId(id),
      size: size,
      constantSalt: constantSalt,
    );
  }

  Future<Result<List<List<Song>>>> getAlbumsSongs(List<Album> albums) async {
    // using Future.wait causes long delay (triggers timeout)
    // for some reason doing the requests sequentially is much faster
    final result = <List<Song>>[];
    for (var a in albums) {
      final r = await getAlbumSongs(a);
      switch (r) {
        case Err():
          return Result.error(r.error);
        case Ok():
          result.add(r.value);
      }
    }
    return Result.ok(result);
  }

  Future<Result<List<List<Song>>>> getArtistSongs(Artist artist) async {
    final albums = await getArtistAlbums(artist);
    switch (albums) {
      case Err():
        return Result.error(albums.error);
      case Ok():
    }
    return getAlbumsSongs(albums.value);
  }

  Future<Result<List<Song>>> getAlbumSongs(Album album) async {
    if (album.songs != null) return Result.ok(album.songs!);
    final result = await getAlbum(album.id);
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(result.value.songs ?? []);
  }

  Future<Result<void>> incrementallyLoadSongs(
    Iterable<Album> albums,
    Future<void> Function(List<Song> songs, bool firstBatch) songsLoaded, {
    bool shuffleAlbums = false,
    bool shuffleSongs = false,
  }) async {
    if (shuffleSongs) {
      shuffleAlbums = true;
    }
    if (albums.isEmpty) {
      return const Result.ok(null);
    }
    final albumList = List.of(albums);
    if (shuffleAlbums) {
      albumList.shuffle();
    }
    final firstSongs = await getAlbumSongs(albumList.first);
    switch (firstSongs) {
      case Err():
        return Result.error(firstSongs.error);
      case Ok():
    }

    final songs = <Song>[];
    bool firstBatch = true;
    if (firstSongs.value.isNotEmpty) {
      if (shuffleSongs) {
        final song = firstSongs.value.removeAt(
          Random().nextInt(firstSongs.value.length),
        );
        await songsLoaded([song], firstBatch);
        firstBatch = false;
        songs.addAll(firstSongs.value);
      } else {
        await songsLoaded(firstSongs.value, firstBatch);
        firstBatch = false;
      }
    }

    if (albumList.length > 1) {
      for (final a in albumList.sublist(1)) {
        final result = await getAlbumSongs(a);
        switch (result) {
          case Err():
            Log.error("Failed to load album songs: ${result.error}");
            continue;
          case Ok():
        }
        songs.addAll(result.value);
      }
    }
    if (shuffleSongs) {
      songs.shuffle();
    }
    await songsLoaded(songs, firstBatch);
    firstBatch = false;
    return const Result.ok(null);
  }

  Future<Result<void>> incrementallyLoadArtistSongs(
    Artist artist,
    Future<void> Function(List<Song> songs, bool firstBatch) songsLoaded, {
    bool shuffleReleases = false,
    bool shuffleSongs = false,
  }) async {
    final albums = await getArtistAlbums(artist);
    switch (albums) {
      case Err():
        return Result.error(albums.error);
      case Ok():
    }
    return incrementallyLoadSongs(
      albums.value,
      songsLoaded,
      shuffleAlbums: shuffleReleases,
      shuffleSongs: shuffleSongs,
    );
  }

  Future<Result<List<Album>>> getArtistAlbums(Artist artist) async {
    if (artist.albums != null) return Result.ok(artist.albums!);

    final result = await getArtist(artist.id);
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    return Result.ok(result.value.albums ?? []);
  }

  void _updateArtistFavorites(
    Iterable<ArtistID3Model>? artists,
    String serverId,
  ) {
    _favorites.updateAll(
      (artists ?? []).map(
        (a) => (
          type: FavoriteType.artist,
          id: scopeId(serverId, a.id),
          starred: a.starred,
        ),
      ),
    );
    _updateAlbumFavorites(
      (artists ?? []).expand((a) => a.album ?? []),
      serverId,
    );
  }

  void _updateAlbumFavorites(Iterable<AlbumID3Model>? albums, String serverId) {
    _favorites.updateAll(
      (albums ?? []).map(
        (a) => (
          type: FavoriteType.album,
          id: scopeId(serverId, a.id),
          starred: a.starred,
        ),
      ),
    );
  }

  Map<String, Iterable<String>> generateQuery(
    Map<String, Iterable<String>> query,
    SubsonicAuth auth, {
    bool constantSalt = false,
  }) {
    return _service.generateQuery(query, auth, constantSalt: constantSalt);
  }
}
