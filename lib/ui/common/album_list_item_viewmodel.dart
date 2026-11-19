/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

class AlbumListItemViewModel extends ChangeNotifier {
  final FavoritesRepository _favoritesRepository;
  final PlaybackManager _playbackManager;
  final SubsonicRepository _subsonic;
  final SongDownloader _downloader;

  final Album album;

  bool _favorite = false;

  bool get favorite => _favorite;

  AlbumListItemViewModel({
    required this._favoritesRepository,
    required this._playbackManager,
    required SubsonicRepository subsonicRepository,
    required SongDownloader songDownloader,
    required this.album,
  }) : _subsonic = subsonicRepository,
       _downloader = songDownloader {
    _favoritesRepository.addListener(_updateFavoriteStatus);
    // the collection record is the sync state, and the downloader owns it
    _downloader.addListener(notifyListeners);
    _updateFavoriteStatus();
  }

  /// Local sync exists only on native: a browser keeps no offline library, so
  /// its menus show no sync entry.
  bool get syncSupported => _downloader.localSyncSupported;

  /// Whether this album was asked to be kept offline. Its songs join the
  /// library as the sync works through them; the row indicator stays the only
  /// per-song visual state.
  bool get synced =>
      _downloader.isCollectionSynced(SyncCollectionType.album, album.id);

  /// Adds the album to the offline library, or takes it out. Enabling fetches
  /// the album's songs first: the library expands an album through the `song`
  /// rows that fetch caches, and the sync resolves each song's format from
  /// them, so a collection whose songs cannot be fetched is not added.
  Future<Result<void>> toggleSync() async {
    if (!synced) {
      final songs = await getSongs();
      switch (songs) {
        case Err():
          return Result.error(songs.error);
        case Ok():
      }
    }
    return _downloader.setCollectionSync(SyncCollectionType.album, album.id);
  }

  Future<Result<void>> toggleFavorite() async {
    _favorite = !favorite;
    notifyListeners();
    final result = await _favoritesRepository.setFavorite(
      FavoriteType.album,
      album.id,
      favorite,
    );
    if (result is Err) {
      _favorite = !favorite;
      notifyListeners();
    }
    return result;
  }

  void _updateFavoriteStatus() {
    final favorite = _favoritesRepository.isFavorite(
      FavoriteType.album,
      album.id,
    );
    if (favorite != _favorite) {
      _favorite = favorite;
      notifyListeners();
    }
  }

  Future<Result<void>> play({bool shuffle = false}) async {
    final result = await _subsonic.getAlbumSongs(album);
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    if (shuffle) {
      result.value.shuffle();
    }
    _playbackManager.player.playOnNextMediaChange();
    await _playbackManager.queue.replace(result.value);
    return const Result.ok(null);
  }

  Future<Result<void>> addToQueue(bool priority) async {
    final result = await _subsonic.getAlbumSongs(album);
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    await _playbackManager.queue.addAll(result.value, priority);
    return const Result.ok(null);
  }

  Future<Result<List<Song>>> getSongs() async {
    return await _subsonic.getAlbumSongs(album);
  }

  @override
  void dispose() {
    _favoritesRepository.removeListener(_updateFavoriteStatus);
    _downloader.removeListener(notifyListeners);
    super.dispose();
  }
}
