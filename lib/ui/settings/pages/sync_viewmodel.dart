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
import 'package:file_picker/file_picker.dart';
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

  /// Whether the library is in the app's own folder, which is what the page's
  /// "Use default location" control is about.
  bool get syncFolderIsDefault => _downloader.syncFolderIsDefault;

  /// Whether this platform has a folder picker the app can use. Android's
  /// picker returns a content URI the app cannot write files to, so there the
  /// page offers the path field alone.
  bool get folderPickerSupported =>
      !kIsWeb &&
      defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS;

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
    // the settings page is a pushed route, so a background sync can outlive it:
    // a snapshot that lands after dispose must not notify a disposed model
    if (_disposed) return;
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

  /// Moves the offline library to [path] and stores the choice. The
  /// downloader validates the path (creates a missing folder, proves it is
  /// writable) and moves the files already synced, so the page only reports
  /// the result.
  Future<Result<void>> updateFolder(String path) =>
      _downloader.setSyncFolder(path);

  /// Puts the library back in the app's own folder.
  Future<Result<void>> resetFolder() => _downloader.resetSyncFolder();

  /// Opens the platform's folder picker and applies what the user chose.
  /// Closing the dialog is no action, so it reports success with nothing
  /// stored. Only shown on platforms [folderPickerSupported] names.
  Future<Result<void>> pickFolder() async {
    final chosen = await FilePicker.getDirectoryPath(
      dialogTitle: "Folder for synced songs",
    );
    if (chosen == null) return const Result.ok(null);
    return updateFolder(chosen);
  }

  @override
  void dispose() {
    _disposed = true;
    _downloader.removeListener(_onDownloaderChanged);
    super.dispose();
  }
}
