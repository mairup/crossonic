/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';

class BrowseViewModel extends ChangeNotifier {
  final SubsonicRepository _subsonic;
  final AuthRepository? _auth;
  final LocalLibrarySource? _localLibrary;

  bool _searchMode = false;
  bool get searchMode => _searchMode;

  FetchStatus _searchStatus = FetchStatus.initial;
  FetchStatus get searchStatus => _searchStatus;

  List<Song> _songs = [];
  List<Song> get songs => _songs;

  List<Album> _albums = [];
  List<Album> get albums => _albums;

  List<Artist> _artists = [];
  List<Artist> get artists => _artists;

  List<Song> _localSongs = [];
  List<Song> get localSongs => _localSongs;

  List<Album> _localAlbums = [];
  List<Album> get localAlbums => _localAlbums;

  List<Artist> _localArtists = [];
  List<Artist> get localArtists => _localArtists;

  bool get hasServerResults =>
      _artists.isNotEmpty || _albums.isNotEmpty || _songs.isNotEmpty;

  bool get hasLocalResults =>
      _localArtists.isNotEmpty ||
      _localAlbums.isNotEmpty ||
      _localSongs.isNotEmpty;

  bool get hasAnyResults => hasServerResults || hasLocalResults;

  String _searchText = "";
  int _searchSeq = 0;

  StreamSubscription? _musicFolderSub;

  BrowseViewModel({
    required SubsonicRepository subsonicRepository,
    required MusicFoldersRepository musicFolders,
    AuthRepository? authRepository,
    this._localLibrary,
  }) : _subsonic = subsonicRepository,
       _auth = authRepository {
    _musicFolderSub = musicFolders.debounced.listen((event) {
      updateSearchText(_searchText);
    });
  }

  bool get supportBPM => _subsonic.supports.getSongs;

  bool get _shouldSearchLocal =>
      !kIsWeb &&
      (_localLibrary?.hasFolder ?? false) &&
      _auth?.activeServerId != AuthRepository.localServerId;

  Future<void> updateSearchText(String search) async {
    final seq = ++_searchSeq;
    _songs = [];
    _albums = [];
    _artists = [];
    _localSongs = [];
    _localAlbums = [];
    _localArtists = [];
    _searchText = search;

    if (search.isEmpty) {
      _searchMode = false;
      _searchStatus = FetchStatus.initial;
      notifyListeners();
      return;
    }

    _searchMode = true;
    _searchStatus = FetchStatus.loading;
    notifyListeners();

    final (serverResult, localResult) = await (
      _subsonic.search(search, artistCount: 3, albumCount: 5, songCount: 15),
      _shouldSearchLocal
          ? _subsonic.search(
              search,
              artistCount: 3,
              albumCount: 5,
              songCount: 15,
              serverId: AuthRepository.localServerId,
            )
          : Future<Result<SearchResult>?>.value(null),
    ).wait;
    if (seq != _searchSeq) return;

    var serverOk = false;
    switch (serverResult) {
      case Err():
        serverOk = false;
      case Ok():
        serverOk = true;
        _songs = serverResult.value.songs.toList();
        _albums = serverResult.value.albums.toList();
        _artists = serverResult.value.artists.toList();
    }

    if (localResult case Ok(:final value)) {
      _localSongs = value.songs.toList();
      _localAlbums = value.albums.toList();
      _localArtists = value.artists.toList();
    }

    _searchStatus = serverOk || hasLocalResults
        ? FetchStatus.success
        : FetchStatus.failure;
    notifyListeners();
  }

  @override
  void dispose() {
    _searchSeq++;
    _musicFolderSub?.cancel();
    super.dispose();
  }
}
