/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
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
/// songs in, the folder it stores them in, the progress of that sync, and the
/// platform gate that hides the page's controls on a browser, which has no
/// offline library.
class SyncViewModel extends ChangeNotifier {
  final SongDownloader _downloader;

  /// The quality the background sync stores songs in, read through to the
  /// downloader that owns it.
  SyncQuality get syncQuality => _downloader.syncQuality;

  /// Whether every favorite song is kept in the offline library.
  bool get favoritesDownload => _downloader.downloadFavorites;

  /// The folder the sync writes to. Null before the app has resolved it.
  String? get syncFolder => _downloader.syncFolder;

  /// Whether the library is in the app's own folder.
  bool get syncFolderIsDefault => _downloader.syncFolderIsDefault;

  /// Human-readable label for the active sync folder.
  String get syncFolderDisplay => _downloader.syncFolderDisplay;

  /// Whether any local synchronization setting differs from its default.
  bool get hasCustomSettings => _downloader.hasCustomSettings;

  bool _busy = false;
  bool get busy => _busy;

  bool _movingFolder = false;
  bool get movingFolder => _movingFolder;

  SyncProgress _progress = const SyncProgress();

  /// The background sync snapshot the display renders.
  SyncProgress get progress => _progress;

  /// The server the sync folder is bound to, by display label, or null when
  /// the folder was never synced from a server or the link was forgotten.
  String? _linkedServerName;
  String? get linkedServerName => _linkedServerName;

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

  bool _disposed = false;

  SyncViewModel({required this._downloader}) {
    _downloader.addListener(_onDownloaderChanged);
    unawaited(_refreshProgress());
  }

  void _onDownloaderChanged() {
    // the downloader owns the settings and the task status map together, so
    // every notification refreshes the page: the settings are read through to
    // the downloader and the progress snapshot is re-read, nothing is mirrored.
    unawaited(_refreshProgress());
  }

  Future<void> _refreshProgress() async {
    final progress = await _downloader.syncProgress();
    final linkedServerName = await _downloader.linkedServerName();
    // the settings page is a pushed route, so a background sync can outlive it:
    // a snapshot that lands after dispose must not notify a disposed model
    if (_disposed) return;
    _progress = progress;
    _linkedServerName = linkedServerName;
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

  /// Opens the platform's folder picker and applies what the user chose.
  /// Returns `true` when a folder was selected and applied, `false` when the
  /// dialog was closed without a choice.
  Future<Result<bool>> pickFolder() async {
    if (_busy) return const Result.ok(false);
    _busy = true;
    _movingFolder = true;
    notifyListeners();
    try {
      return await _downloader.pickSyncFolder();
    } finally {
      _busy = false;
      _movingFolder = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  /// Drops the folder's server binding: the files stay, and the next sync
  /// downloads what it cannot match again. The downloader notifies, which
  /// refreshes the page; the explicit notify covers a binding that was
  /// already null.
  Future<void> forgetFolderLink() async {
    await _downloader.forgetFolderLink();
    if (!_disposed) notifyListeners();
  }

  /// The server the sync folder caches, or null when none was picked yet.
  String? get syncServerConfigId => _downloader.syncServerConfigId;

  /// The servers the user can pick as the sync server, in registry order.
  List<({String id, String label})> get syncServerOptions =>
      _downloader.syncServerOptions();

  /// Whether the cache holds files of [serverId], so changing the sync server
  /// needs the user's decision for them: keep as custom files, or clear and
  /// re-sync.
  Future<bool> syncServerCacheConflict(String serverId) =>
      _downloader.syncServerCacheConflict(serverId);

  /// Applies the sync-server change with the user's decision for the existing
  /// cache. The downloader notifies, which refreshes the page; the explicit
  /// notify covers a change that kept everything as it was.
  Future<Result<void>> setSyncServer(
    String? serverId, {
    bool keepCacheAsCustom = true,
  }) async {
    final result = await _downloader.setSyncServer(
      serverId,
      keepCacheAsCustom: keepCacheAsCustom,
    );
    if (!_disposed) notifyListeners();
    return result;
  }

  /// Resets all local synchronization settings to their defaults.
  Future<Result<void>> resetDefaults() async {
    if (_busy) return const Result.ok(null);
    _busy = true;
    _movingFolder = true;
    notifyListeners();
    try {
      return await _downloader.resetSyncSettings();
    } finally {
      _busy = false;
      _movingFolder = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _downloader.removeListener(_onDownloaderChanged);
    super.dispose();
  }
}
