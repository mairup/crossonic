/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/
 */

import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';

/// The state the Local Synchronization page shows. Everything comes from
/// [SongDownloader], the single source of local sync state: whether the
/// favorite songs are kept offline, the quality the background sync stores
/// songs in, and the platform gate that hides the page's controls on a
/// browser, which has no offline library.
class SyncViewModel extends ChangeNotifier {
  final SongDownloader _downloader;

  SyncQuality _quality;

  SyncQuality get syncQuality => _quality;

  bool _favoritesDownload;

  /// Whether every favorite song is kept in the offline library.
  bool get favoritesDownload => _favoritesDownload;

  /// There is nothing to configure on a browser: it has no offline library.
  bool get localSyncSupported => _downloader.localSyncSupported;

  SyncViewModel({required SongDownloader downloader})
    : _downloader = downloader,
      _quality = downloader.syncQuality,
      _favoritesDownload = downloader.downloadFavorites {
    _downloader.addListener(_onDownloaderChanged);
  }

  void _onDownloaderChanged() {
    final quality = _downloader.syncQuality;
    final favorites = _downloader.downloadFavorites;
    if (_quality == quality && _favoritesDownload == favorites) return;
    _quality = quality;
    _favoritesDownload = favorites;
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
