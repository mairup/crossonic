/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

class SongListItemViewModel extends ChangeNotifier {
  final FavoritesRepository _favoritesRepository;

  final PlaybackManager _playbackManager;
  StreamSubscription? _currentSubscription;
  StreamSubscription? _statusSubscription;

  final Song song;

  final SongDownloader? _downloader;

  /// Whether this item shows the offline download state. The web client saves
  /// a single file to the browser's downloads and keeps nothing, so it has no
  /// state to show.
  final bool trackDownloadStatus;

  bool _favorite = false;

  bool get favorite => _favorite;

  DownloadStatus get downloadStatus {
    if (!trackDownloadStatus) return DownloadStatus.none;
    return _downloader?.getStatus(song.id) ?? DownloadStatus.none;
  }

  String? _currentSongId;
  PlaybackStatus _playbackStatus = PlaybackStatus.stopped;

  PlaybackStatus? get playbackStatus =>
      _currentSongId == song.id ? _playbackStatus : null;

  SongListItemViewModel({
    required this._favoritesRepository,
    required this._playbackManager,
    required this.song,
    this._downloader,
    this.trackDownloadStatus = true,
    bool disablePlaybackStatus = false,
  }) {
    _favoritesRepository.addListener(_updateFavoriteStatus);

    if (_downloader != null && trackDownloadStatus) {
      // saving to disk keeps no state, so only an offline library reports
      // download progress
      _downloader.addListener(_onDownloadStatusChanged);
    }

    if (!disablePlaybackStatus) {
      _currentSubscription = _playbackManager.queue.current.listen((current) {
        final newId = current?.id;
        final wasCurrent = _currentSongId == song.id;
        final isCurrent = newId == song.id;
        _currentSongId = newId;
        if (wasCurrent != isCurrent) {
          notifyListeners();
        }
      });
      _statusSubscription = _playbackManager.player.playbackStatus.listen((
        status,
      ) {
        _playbackStatus = status;
        if (_currentSongId == song.id) {
          notifyListeners();
        }
      });
      _currentSongId = _playbackManager.queue.current.value?.id;
      _playbackStatus = _playbackManager.player.playbackStatus.value;
    }

    _updateFavoriteStatus();
  }

  Future<Result<void>> toggleFavorite() async {
    _favorite = !favorite;
    notifyListeners();
    final result = await _favoritesRepository.setFavorite(
      FavoriteType.song,
      song.id,
      favorite,
    );
    if (result is Err) {
      _favorite = !favorite;
      notifyListeners();
    }
    return result;
  }

  Future<void> play() async {
    await _playbackManager.player.play();
  }

  Future<void> pause() async {
    await _playbackManager.player.pause();
  }

  Future<void> playSong() async {
    _playbackManager.player.playOnNextMediaChange();
    await _playbackManager.queue.replace([song]);
  }

  void _updateFavoriteStatus() {
    final favorite = _favoritesRepository.isFavorite(
      FavoriteType.song,
      song.id,
    );
    if (favorite != _favorite) {
      _favorite = favorite;
      notifyListeners();
    }
  }

  void addToQueue(bool priority) {
    _playbackManager.queue.add(song, priority);
  }

  bool _pendingDownload = false;
  bool _downloadFailed = false;

  Future<Result<void>> toggleDownload() async {
    if (_downloader == null) return const Result.ok(null);
    final result = await _downloader.toggleDownload(song);
    if (result is Ok && downloadStatus == DownloadStatus.enqueued) {
      _pendingDownload = true;
    }
    return result;
  }

  /// Saves the song to the machine as a single file, for the web client: the
  /// browser's own download UI is the progress and nothing is kept for offline
  /// playback.
  Future<Result<void>> saveToDisk() async {
    final downloader = _downloader;
    if (downloader == null) {
      return const Result.error(
        AppException("Saving files is not supported on this platform"),
      );
    }
    return downloader.saveToDisk(song);
  }

  /// Saves the song to the machine as a single named file on native
  /// platforms: the platform's own save dialog picks the location, nothing
  /// is recorded and the offline library is untouched. Returns the saved
  /// path, [CanceledException] when the dialog was closed, and the real
  /// error otherwise.
  Future<Result<String>> saveToDevice() async {
    final downloader = _downloader;
    if (downloader == null) {
      return const Result.error(
        AppException("Saving files is not supported on this platform"),
      );
    }
    return downloader.downloadToFile(song);
  }

  /// Saves [song] in [choice]'s format through the shared transfer path.
  Future<Result<String>> saveChoice(
    DownloadChoice choice, {
    DownloadProgress? onProgress,
    DownloadCancellation? cancellation,
  }) async {
    final downloader = _downloader;
    if (downloader == null) {
      return const Result.error(
        AppException("Saving files is not supported on this platform"),
      );
    }
    return downloader.saveWithChoice(
      song,
      choice,
      onProgress: onProgress,
      cancellation: cancellation,
    );
  }

  /// True once after a download that this item started has failed
  /// (e.g. the server-side transcode); the widget surfaces a toast.
  bool consumeDownloadFailure() {
    if (!_downloadFailed) return false;
    _downloadFailed = false;
    return true;
  }

  void _onDownloadStatusChanged() {
    // a download that was enqueued and vanished without leaving a file
    // behind: the transcode failed on the server
    if (_pendingDownload && downloadStatus == DownloadStatus.none) {
      _pendingDownload = false;
      _downloadFailed = true;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _favoritesRepository.removeListener(_updateFavoriteStatus);
    _downloader?.removeListener(_onDownloadStatusChanged);
    _currentSubscription?.cancel();
    _statusSubscription?.cancel();
    super.dispose();
  }
}
