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
/// [SongDownloader], the single source of local sync state: the quality the
/// background sync stores songs in, and the platform gate that hides the page
/// on a browser, which has no offline library.
class SyncViewModel extends ChangeNotifier {
  final SongDownloader _downloader;

  SyncQuality _quality;

  SyncQuality get syncQuality => _quality;

  /// There is nothing to configure on a browser: it has no offline library.
  bool get localSyncSupported => _downloader.localSyncSupported;

  SyncViewModel({required SongDownloader downloader})
    : _downloader = downloader,
      _quality = downloader.syncQuality {
    _downloader.addListener(_onDownloaderChanged);
  }

  void _onDownloaderChanged() {
    if (_quality == _downloader.syncQuality) return;
    _quality = _downloader.syncQuality;
    notifyListeners();
  }

  /// Writes the quality and reports the result. The setting is persisted, and
  /// the sync re-fetches the files stored in the format the old setting asked
  /// for, so the page has nothing to do beyond reporting a failure.
  Future<Result<void>> updateQuality(SyncQuality quality) =>
      _downloader.setSyncQuality(quality);

  @override
  void dispose() {
    _downloader.removeListener(_onDownloaderChanged);
    super.dispose();
  }
}
