/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/album_info_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/album_list2_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/album_versions_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/albumid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/appears_on_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artist_info2_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artistid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artists_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/genres_model.dart';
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
import 'package:flutter/foundation.dart';

class CompositeSubsonicService extends SubsonicService {
  final String localServerId;
  final SubsonicService local;

  CompositeSubsonicService({required this.localServerId, required this.local});

  bool _isLocal(Connection con) => con.serverId == localServerId;

  @override
  Future<Result<void>> updatePlaylist(
    Connection con,
    String playlistId, {
    String? name,
    String? comment,
    Iterable<String> songIdToAdd = const [],
    Iterable<int> songIndexToRemove = const [],
  }) {
    if (_isLocal(con)) {
      return local.updatePlaylist(
        con,
        playlistId,
        name: name,
        comment: comment,
        songIdToAdd: songIdToAdd,
        songIndexToRemove: songIndexToRemove,
      );
    }
    return super.updatePlaylist(
      con,
      playlistId,
      name: name,
      comment: comment,
      songIdToAdd: songIdToAdd,
      songIndexToRemove: songIndexToRemove,
    );
  }

  @override
  Future<Result<void>> setPlaylistCover(
    Connection con,
    String id,
    String mime,
    Uint8List cover,
  ) {
    if (_isLocal(con)) return local.setPlaylistCover(con, id, mime, cover);
    return super.setPlaylistCover(con, id, mime, cover);
  }

  @override
  Future<Result<PlaylistsModel>> getPlaylists(Connection con) {
    if (_isLocal(con)) return local.getPlaylists(con);
    return super.getPlaylists(con);
  }

  @override
  Future<Result<PlaylistModel>> getPlaylist(Connection con, String id) {
    if (_isLocal(con)) return local.getPlaylist(con, id);
    return super.getPlaylist(con, id);
  }

  @override
  Future<Result<void>> deletePlaylist(Connection con, String id) {
    if (_isLocal(con)) return local.deletePlaylist(con, id);
    return super.deletePlaylist(con, id);
  }

  @override
  Future<Result<PlaylistModel?>> createPlaylist(
    Connection con, {
    String? playlistId,
    String? playlistName,
    Iterable<String> songIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.createPlaylist(
        con,
        playlistId: playlistId,
        playlistName: playlistName,
        songIds: songIds,
      );
    }
    return super.createPlaylist(
      con,
      playlistId: playlistId,
      playlistName: playlistName,
      songIds: songIds,
    );
  }

  @override
  Future<Result<ChildModel>> getSong(Connection con, String id) {
    if (_isLocal(con)) return local.getSong(con, id);
    return super.getSong(con, id);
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
  }) {
    if (_isLocal(con)) {
      return local.getSongs(
        con,
        search: search,
        starred: starred,
        minBpm: minBpm,
        maxBpm: maxBpm,
        fromYear: fromYear,
        toYear: toYear,
        genres: genres,
        artistIds: artistIds,
        albumIds: albumIds,
        orderBy: orderBy,
        orderDesc: orderDesc,
        seed: seed,
        count: count,
        offset: offset,
        musicFolderIds: musicFolderIds,
      );
    }
    return super.getSongs(
      con,
      search: search,
      starred: starred,
      minBpm: minBpm,
      maxBpm: maxBpm,
      fromYear: fromYear,
      toYear: toYear,
      genres: genres,
      artistIds: artistIds,
      albumIds: albumIds,
      orderBy: orderBy,
      orderDesc: orderDesc,
      seed: seed,
      count: count,
      offset: offset,
      musicFolderIds: musicFolderIds,
    );
  }

  @override
  Future<Result<SongsModel>> getSongsByGenre(
    Connection con,
    String genre, {
    int? count,
    int? offset,
    List<int> musicFolderIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.getSongsByGenre(
        con,
        genre,
        count: count,
        offset: offset,
        musicFolderIds: musicFolderIds,
      );
    }
    return super.getSongsByGenre(
      con,
      genre,
      count: count,
      offset: offset,
      musicFolderIds: musicFolderIds,
    );
  }

  @override
  Future<Result<LyricsModel>> getLyrics(
    Connection con,
    String artist,
    String title,
  ) {
    if (_isLocal(con)) return local.getLyrics(con, artist, title);
    return super.getLyrics(con, artist, title);
  }

  @override
  Future<Result<LyricsListModel>> getLyricsBySongId(Connection con, String id) {
    if (_isLocal(con)) return local.getLyricsBySongId(con, id);
    return super.getLyricsBySongId(con, id);
  }

  @override
  Future<Result<GenresModel>> getGenres(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.getGenres(con, musicFolderIds: musicFolderIds);
    }
    return super.getGenres(con, musicFolderIds: musicFolderIds);
  }

  @override
  Future<Result<void>> scrobble(
    Connection con,
    Iterable<({String songId, DateTime time, Duration listenDuration})>
    scrobbles,
    bool submission,
    bool includeListenDuration,
  ) {
    if (_isLocal(con)) {
      return local.scrobble(con, scrobbles, submission, includeListenDuration);
    }
    return super.scrobble(con, scrobbles, submission, includeListenDuration);
  }

  @override
  Future<Result<ListenBrainzConfigModel>> getListenBrainzConfig(
    Connection con,
  ) {
    if (_isLocal(con)) return local.getListenBrainzConfig(con);
    return super.getListenBrainzConfig(con);
  }

  @override
  Future<Result<ListenBrainzConfigModel>> connectListenBrainz(
    Connection con,
    String token,
  ) {
    if (_isLocal(con)) return local.connectListenBrainz(con, token);
    return super.connectListenBrainz(con, token);
  }

  @override
  Future<Result<ListenBrainzConfigModel>> updateListenBrainzConfig(
    Connection con, {
    bool? scrobble,
    bool? syncFeedback,
  }) {
    if (_isLocal(con)) {
      return local.updateListenBrainzConfig(
        con,
        scrobble: scrobble,
        syncFeedback: syncFeedback,
      );
    }
    return super.updateListenBrainzConfig(
      con,
      scrobble: scrobble,
      syncFeedback: syncFeedback,
    );
  }

  @override
  Future<Result<ScanStatusModel>> startScan(
    Connection con, {
    bool fullScan = false,
  }) {
    if (_isLocal(con)) return local.startScan(con, fullScan: fullScan);
    return super.startScan(con, fullScan: fullScan);
  }

  @override
  Future<Result<ScanStatusModel>> getScanStatus(Connection con) {
    if (_isLocal(con)) return local.getScanStatus(con);
    return super.getScanStatus(con);
  }

  @override
  Future<Result<ArtistsModel>> getArtists(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.getArtists(con, musicFolderIds: musicFolderIds);
    }
    return super.getArtists(con, musicFolderIds: musicFolderIds);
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
  }) {
    if (_isLocal(con)) {
      return local.search3(
        con,
        query,
        artistCount: artistCount,
        artistOffset: artistOffset,
        albumCount: albumCount,
        albumOffset: albumOffset,
        songCount: songCount,
        songOffset: songOffset,
        onlyAlbumArtists: onlyAlbumArtists,
        musicFolderIds: musicFolderIds,
      );
    }
    return super.search3(
      con,
      query,
      artistCount: artistCount,
      artistOffset: artistOffset,
      albumCount: albumCount,
      albumOffset: albumOffset,
      songCount: songCount,
      songOffset: songOffset,
      onlyAlbumArtists: onlyAlbumArtists,
      musicFolderIds: musicFolderIds,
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
  }) {
    if (_isLocal(con)) {
      return local.getAlbumList2(
        con,
        type,
        size: size,
        offset: offset,
        fromYear: fromYear,
        toYear: toYear,
        genre: genre,
        seed: seed,
        musicFolderIds: musicFolderIds,
      );
    }
    return super.getAlbumList2(
      con,
      type,
      size: size,
      offset: offset,
      fromYear: fromYear,
      toYear: toYear,
      genre: genre,
      seed: seed,
      musicFolderIds: musicFolderIds,
    );
  }

  @override
  Future<Result<ArtistInfo2Model>> getArtistInfo2(
    Connection con,
    String id, {
    int? count,
    bool? includeNotPresent,
  }) {
    if (_isLocal(con)) {
      return local.getArtistInfo2(
        con,
        id,
        count: count,
        includeNotPresent: includeNotPresent,
      );
    }
    return super.getArtistInfo2(
      con,
      id,
      count: count,
      includeNotPresent: includeNotPresent,
    );
  }

  @override
  Future<Result<ArtistID3Model>> getArtist(Connection con, String id) {
    if (_isLocal(con)) return local.getArtist(con, id);
    return super.getArtist(con, id);
  }

  @override
  Future<Result<AppearsOnModel>> getAppearsOn(
    Connection con,
    String artistId, {
    List<int> musicFolderIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.getAppearsOn(con, artistId, musicFolderIds: musicFolderIds);
    }
    return super.getAppearsOn(con, artistId, musicFolderIds: musicFolderIds);
  }

  @override
  Future<Result<AlbumVersionsModel>> getAlternateAlbumVersions(
    Connection con,
    String albumId, {
    List<int> musicFolderIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.getAlternateAlbumVersions(
        con,
        albumId,
        musicFolderIds: musicFolderIds,
      );
    }
    return super.getAlternateAlbumVersions(
      con,
      albumId,
      musicFolderIds: musicFolderIds,
    );
  }

  @override
  Future<Result<AlbumInfoModel>> getAlbumInfo2(Connection con, String id) {
    if (_isLocal(con)) return local.getAlbumInfo2(con, id);
    return super.getAlbumInfo2(con, id);
  }

  @override
  Future<Result<AlbumID3Model>> getAlbum(Connection con, String id) {
    if (_isLocal(con)) return local.getAlbum(con, id);
    return super.getAlbum(con, id);
  }

  @override
  Future<Result<void>> star(
    Connection con, {
    Iterable<String> ids = const [],
    Iterable<String> albumIds = const [],
    Iterable<String> artistIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.star(
        con,
        ids: ids,
        albumIds: albumIds,
        artistIds: artistIds,
      );
    }
    return super.star(con, ids: ids, albumIds: albumIds, artistIds: artistIds);
  }

  @override
  Future<Result<void>> unstar(
    Connection con, {
    Iterable<String> ids = const [],
    Iterable<String> albumIds = const [],
    Iterable<String> artistIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.unstar(
        con,
        ids: ids,
        albumIds: albumIds,
        artistIds: artistIds,
      );
    }
    return super.unstar(
      con,
      ids: ids,
      albumIds: albumIds,
      artistIds: artistIds,
    );
  }

  @override
  Future<Result<Starred2Model>> getStarred2(
    Connection con, {
    List<int> musicFolderIds = const [],
  }) {
    if (_isLocal(con)) {
      return local.getStarred2(con, musicFolderIds: musicFolderIds);
    }
    return super.getStarred2(con, musicFolderIds: musicFolderIds);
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
  }) {
    if (_isLocal(con)) {
      return local.getRandomSongs(
        con,
        size: size,
        offset: offset,
        seed: seed,
        genre: genre,
        fromYear: fromYear,
        toYear: toYear,
        musicFolderIds: musicFolderIds,
      );
    }
    return super.getRandomSongs(
      con,
      size: size,
      offset: offset,
      seed: seed,
      genre: genre,
      fromYear: fromYear,
      toYear: toYear,
      musicFolderIds: musicFolderIds,
    );
  }

  @override
  Future<Result<MusicFoldersModel>> getMusicFolders(Connection con) {
    if (_isLocal(con)) return local.getMusicFolders(con);
    return super.getMusicFolders(con);
  }

  @override
  Future<Result<void>> ping(Connection con) {
    if (_isLocal(con)) return local.ping(con);
    return super.ping(con);
  }

  @override
  Future<Result<Iterable<OpenSubsonicExtensionModel>>>
  getOpenSubsonicExtensions(Connection con) {
    if (_isLocal(con)) return local.getOpenSubsonicExtensions(con);
    return super.getOpenSubsonicExtensions(con);
  }

  @override
  Future<Result<TokenInfoModel>> tokenInfo(Connection con) {
    if (_isLocal(con)) return local.tokenInfo(con);
    return super.tokenInfo(con);
  }

  @override
  Future<Result<ServerInfo>> fetchServerInfo(Uri baseUri) {
    if (baseUri.scheme == 'local') return local.fetchServerInfo(baseUri);
    return super.fetchServerInfo(baseUri);
  }
}
