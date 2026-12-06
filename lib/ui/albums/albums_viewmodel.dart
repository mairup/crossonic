/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:math';

import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

enum AlbumsPageMode {
  alphabetical,
  favorites,
  random,
  recentlyAdded,
  recentlyPlayed,
  frequentlyPlayed,
  genre,
}

/// The page modes the home sections link to and that therefore read the
/// merged, deduplicated library instead of the active server alone.
/// [AlbumsPageMode.alphabetical] and [AlbumsPageMode.genre] have no merged
/// equivalent and keep reading the active server.
const Set<AlbumsPageMode> _mergedModes = {
  AlbumsPageMode.favorites,
  AlbumsPageMode.random,
  AlbumsPageMode.recentlyAdded,
  AlbumsPageMode.recentlyPlayed,
  AlbumsPageMode.frequentlyPlayed,
};

AlbumsSortMode _sortModeFor(AlbumsPageMode mode) => switch (mode) {
  AlbumsPageMode.alphabetical => AlbumsSortMode.alphabetical,
  AlbumsPageMode.favorites => AlbumsSortMode.starred,
  AlbumsPageMode.frequentlyPlayed => AlbumsSortMode.frequentlyPlayed,
  AlbumsPageMode.random => AlbumsSortMode.random,
  AlbumsPageMode.recentlyAdded => AlbumsSortMode.recentlyAdded,
  AlbumsPageMode.recentlyPlayed => AlbumsSortMode.recentlyPlayed,
  AlbumsPageMode.genre =>
    AlbumsSortMode.alphabetical, // shouldn't happen
};

class AlbumsViewModel extends ChangeNotifier {
  final SubsonicRepository _subsonic;

  /// The merged library the home-linked modes read. When null (tests, or a
  /// caller that has no merged source) those modes fall back to the active
  /// server; the page always provides it, so "see all" never falls back.
  final MultiSourceLibrary? _library;

  static final int _pageSize = 250;

  AlbumsPageMode _mode;
  AlbumsPageMode get mode => _mode;
  set mode(AlbumsPageMode mode) {
    if (mode == AlbumsPageMode.genre) {
      throw Exception("genre mode can only be set via constructor");
    }
    _mode = mode;
    refresh();
  }

  final List<Album> albums = [];

  bool _reachedEnd = false;
  int get _nextPage => (albums.length / _pageSize).ceil();

  FetchStatus _status = FetchStatus.initial;
  FetchStatus get status => _status;

  final String _genre;
  final String? _initialSeed;

  StreamSubscription? _musicFolderSub;

  AlbumsViewModel({
    required SubsonicRepository subsonic,
    required MusicFoldersRepository musicFolders,
    required AlbumsPageMode mode,
    String? initialSeed,
    this._library,
  }) : _subsonic = subsonic,
       _mode = mode,
       _genre = "",
       _initialSeed =
           subsonic.supports.randomSeed && mode == AlbumsPageMode.random
           ? initialSeed
           : null {
    if (mode == AlbumsPageMode.genre) {
      throw Exception(
        "cannot set genre mode in default constructor, use genre constructor instead",
      );
    }
    this.mode = mode;
    _musicFolderSub = musicFolders.debounced.listen((event) {
      refresh(keepSeed: true);
    });
  }

  AlbumsViewModel.genre({
    required this._subsonic,
    required this._genre,
    required MusicFoldersRepository musicFolders,
  }) : _library = null,
       _mode = AlbumsPageMode.genre,
       _initialSeed = null {
    refresh();
    _musicFolderSub = musicFolders.debounced.listen((event) {
      refresh(keepSeed: true);
    });
  }

  Future<void> nextPage() async {
    if (_reachedEnd ||
        (_mode == AlbumsPageMode.random && !_subsonic.supports.randomSeed)) {
      return;
    }
    return await _fetch(_nextPage);
  }

  Future<void> refresh({bool keepSeed = false}) async {
    return await _fetch(0, keepSeedOnRefresh: keepSeed);
  }

  String? _seed;
  Future<void> _fetch(int page, {bool keepSeedOnRefresh = false}) async {
    if (_status == FetchStatus.loading) return;
    _status = FetchStatus.loading;

    if (page == 0 && _subsonic.supports.randomSeed) {
      if (_seed == null && _initialSeed != null) {
        _seed = _initialSeed;
      } else if (!keepSeedOnRefresh) {
        _seed = Random().nextDouble().toString();
      }
    }

    if (page * _pageSize < albums.length) {
      albums.removeRange(page * _pageSize, albums.length);
    }
    notifyListeners();

    // random without a seed the server understands cannot page stably, so it
    // draws one big batch instead (same guard as before the merged reads).
    final noSeedRandom =
        _mode == AlbumsPageMode.random && !_subsonic.supports.randomSeed;
    final size = noSeedRandom ? 500 : _pageSize;
    final offset = page * _pageSize;

    if (_mode == AlbumsPageMode.genre) {
      final result = await _subsonic.getAlbumsByGenre(
        _genre,
        _pageSize,
        offset,
      );
      switch (result) {
        case Err():
          _status = FetchStatus.failure;
          notifyListeners();
          return;
        case Ok():
      }
      _status = FetchStatus.success;
      _reachedEnd = result.value.length < _pageSize;
      albums.addAll(result.value);
      notifyListeners();
      return;
    }

    if (_library != null && _mergedModes.contains(_mode)) {
      final result = await _library.albums(
        type: albumListTypeFor(_sortModeFor(_mode)),
        seed: _mode == AlbumsPageMode.random ? _seed : null,
        size: size,
        offset: offset,
      );
      // a failed source is skipped; only when every source failed does the
      // page show its failure state.
      if (result.items.isEmpty && result.failures.isNotEmpty) {
        _status = FetchStatus.failure;
        notifyListeners();
        return;
      }
      _status = FetchStatus.success;
      _reachedEnd = result.items.length < size;
      albums.addAll(result.items);
      notifyListeners();
      return;
    }

    final result = await _subsonic.getAlbums(
      _sortModeFor(_mode),
      size,
      offset,
      _seed,
    );
    switch (result) {
      case Err():
        _status = FetchStatus.failure;
        notifyListeners();
        return;
      case Ok():
    }
    _status = FetchStatus.success;
    _reachedEnd = result.value.length < size;
    albums.addAll(result.value);
    notifyListeners();
  }

  @override
  void dispose() {
    _musicFolderSub?.cancel();
    super.dispose();
  }
}
