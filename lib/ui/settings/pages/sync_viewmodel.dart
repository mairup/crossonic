/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/
 */

import 'dart:async';

import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';

/// What the background sync display in the settings page shows. Derived from
/// the [SyncProgress] counts, never stored: the display cannot claim a state
/// the downloader is not in.
enum SyncStatus {
  /// Nothing in the offline library: there is no background sync to show.
  hidden,

  /// Songs are queued or transferring.
  syncing,

  /// Songs are missing and nothing is moving right now: every queued task is
  /// paused, or the sync is waiting for metadata the server has not served.
  paused,

  /// Every song in the library is on disk.
  complete,
}

/// The state the Local Synchronization page shows. Everything comes from
/// [SongDownloader], the single source of local sync state: whether the
/// favorite songs are kept offline, the quality the background sync stores
/// songs in, the progress of that sync, and the platform gate that hides the
/// page's controls on a browser, which has no offline library.
class SyncViewModel extends ChangeNotifier {
  final SongDownloader _downloader;

  SyncQuality _quality;

  SyncQuality get syncQuality => _quality;

  bool _favoritesDownload;

  /// Whether every favorite song is kept in the offline library.
  bool get favoritesDownload => _favoritesDownload;

  SyncProgress _progress = const SyncProgress();

  /// The background sync snapshot the display renders.
  SyncProgress get progress => _progress;

  /// The state the display shows for that snapshot.
  SyncStatus get status {
    if (_progress.total == 0) return SyncStatus.hidden;
    // a queued task that is not paused can start, so the sync is moving
    if (_progress.downloading > 0 || _progress.queued > _progress.paused) {
      return SyncStatus.syncing;
    }
    if (_progress.remaining > 0) return SyncStatus.paused;
    return SyncStatus.complete;
  }

  /// There is nothing to configure on a browser: it has no offline library.
  bool get localSyncSupported => _downloader.localSyncSupported;

  SyncViewModel({required SongDownloader downloader})
    : _downloader = downloader,
      _quality = downloader.syncQuality,
      _favoritesDownload = downloader.downloadFavorites {
    _downloader.addListener(_onDownloaderChanged);
    unawaited(_refreshProgress());
  }

  void _onDownloaderChanged() {
    final quality = _downloader.syncQuality;
    final favorites = _downloader.downloadFavorites;
    final changed = quality != _quality || favorites != _favoritesDownload;
    _quality = quality;
    _favoritesDownload = favorites;
    if (changed) notifyListeners();
    // the download status map changes on every task status update, so the
    // progress is re-read on every notification, not only on setting changes
    unawaited(_refreshProgress());
  }

  Future<void> _refreshProgress() async {
    final progress = await _downloader.syncProgress();
    if (
      progress.total == _progress.total &&
      progress.downloaded == _progress.downloaded &&
      progress.queued == _progress.queued &&
      progress.downloading == _progress.downloading &&
      progress.paused == _progress.paused &&
      progress.failed == _progress.failed &&
      progress.target == _progress.target
    ) {
      return;
    }
    _progress = progress;
    notifyListeners();
  }

  /// Writes the quality and reports the result. The setting is persisted, and
  /// the sync re-fetches the files stored in the format the old setting asked
  /// for, so the page has nothing to do beyond reporting a failure.
  Future<Result<void>> updateQuality(SyncQuality quality) =>
      _downloader.setSyncQuality(quality);

  /// Turns "keep every favorite song offline" on or off. The downloader does
  /// the work (it fetches the favorites before it enables, so the metadata is
  /// there to download, and it prunes the files of unstarred songs), so the
  /// page only shows the state and reports a failure.
  Future<Result<void>> setFavoritesDownload(bool download) =>
      _downloader.setFavoritesDownload(download);

  @override
  void dispose() {
    _downloader.removeListener(_onDownloaderChanged);
    super.dispose();
  }
}
