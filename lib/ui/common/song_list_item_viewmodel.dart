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

  /// Local sync exists only on native: a browser hands single files to the
  /// platform and keeps no library, so its menus show no sync entry at all.
  bool get syncSupported => _downloader?.localSyncSupported ?? false;

  /// Whether this song is on disk. This is the state the row indicator already
  /// shows, so the menu reads the same source and adds no second indicator.
  bool get synced => downloadStatus == DownloadStatus.downloaded;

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
      _lastDownloadStatus = downloadStatus;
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
  DownloadStatus _lastDownloadStatus = DownloadStatus.none;

  Future<Result<void>> toggleDownload() async {
    if (_downloader == null) return const Result.ok(null);
    // The status listener fires during the await: removing a download clears
    // the status and notifies before this call returns, and a pending flag
    // left standing at that moment reads the removal as a failed transcode.
    _pendingDownload = false;
    final result = await _downloader.toggleDownload(song);
    if (result is Ok) {
      // The toggle is symmetric: an Ok result that leaves no enqueued status
      // means the download was REMOVED, and clearing the status must not read
      // as a failure in _onDownloadStatusChanged.
      _pendingDownload = downloadStatus == DownloadStatus.enqueued;
    }
    return result;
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
    }
    // the row indicator and the sync menu label read this status, so a change
    // reaching the downloader (a file landing, a removal) has to reach the
    // widget as well
    if (downloadStatus != _lastDownloadStatus) {
      _lastDownloadStatus = downloadStatus;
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
