/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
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
  Future<Result<ChildModel>> getSong(Connection con, String id) async =>
      _notImplemented();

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
  }) async => _notImplemented();

  @override
  Future<Result<SongsModel>> getSongsByGenre(
    Connection con,
    String genre, {
    int? count,
    int? offset,
    List<int> musicFolderIds = const [],
  }) async => _notImplemented();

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
  }) async => _notImplemented();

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
  }) async => _notImplemented();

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
  }) async => _notImplemented();

  @override
  Future<Result<ArtistInfo2Model>> getArtistInfo2(
    Connection con,
    String id, {
    int? count,
    bool? includeNotPresent,
  }) async => _notImplemented();

  @override
  Future<Result<ArtistID3Model>> getArtist(Connection con, String id) async =>
      _notImplemented();

  @override
  Future<Result<AppearsOnModel>> getAppearsOn(
    Connection con,
    String artistId, {
    List<int> musicFolderIds = const [],
  }) async => _notImplemented();

  @override
  Future<Result<AlbumVersionsModel>> getAlternateAlbumVersions(
    Connection con,
    String albumId, {
    List<int> musicFolderIds = const [],
  }) async => _notImplemented();

  @override
  Future<Result<AlbumInfoModel>> getAlbumInfo2(
    Connection con,
    String id,
  ) async => _notImplemented();

  @override
  Future<Result<AlbumID3Model>> getAlbum(Connection con, String id) async =>
      _notImplemented();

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
  }) async => _notImplemented();

  @override
  Future<Result<MusicFoldersModel>> getMusicFolders(Connection con) async =>
      _notImplemented();

  @override
  Future<Result<void>> ping(Connection con) async => _notImplemented();

  @override
  Future<Result<Iterable<OpenSubsonicExtensionModel>>>
  getOpenSubsonicExtensions(Connection con) async => _notImplemented();

  @override
  Future<Result<TokenInfoModel>> tokenInfo(Connection con) async =>
      _notImplemented();

  @override
  Future<Result<ServerInfo>> fetchServerInfo(Uri baseUri) async =>
      _notImplemented();
}
