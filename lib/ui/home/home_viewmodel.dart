/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:math';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/home/home_refresh_coordinator.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';

class HomeViewModel extends ChangeNotifier {
  final HomeLayoutSettings _settings;
  final SubsonicRepository _subsonic;
  final LocalLibrarySource _library;
  final SongDownloader _downloader;
  final AuthRepository? _auth;

  final StreamController<bool> _refreshStream = StreamController.broadcast();
  Stream<bool> get refreshStream => _refreshStream.stream;

  List<HomeContentOption> _content = [];
  List<HomeContentOption> get content => _content;

  String? _seed;
  String? get seed => _seed;

  StreamSubscription? _musicFolderSub;

  late final HomeRefreshCoordinator _refreshCoordinator;

  final Set<Future<void>> _pendingSections = {};

  bool _disposed = false;
  bool _localBusy = false;
  String? _lastServerId;
  bool _wasLocalScanning = false;
  String? _lastLocalFolder;

  /// Whether the on-device personal library is currently selected as active.
  bool get isLocalActive =>
      !kIsWeb && _auth?.activeServerId == AuthRepository.localServerId;

  bool get localHasFolder => _library.hasFolder;
  bool get localScanning => _library.scanning;
  String get localFolderDisplay => _library.folderDisplay;
  bool get localBusy => _localBusy;

  /// Registers a running section reload so `refresh()` can wait for it. The
  /// page's refresh indicator must stay up until the sections that the event
  /// triggered have actually reloaded, not for a fixed delay.
  void trackSectionRefresh(Future<void> future) {
    _pendingSections.add(future);
    future.whenComplete(() {
      _pendingSections.remove(future);
    }).ignore();
  }

  HomeViewModel({
    required this._settings,
    required SubsonicRepository subsonicRepository,
    required MusicFoldersRepository musicFolders,
    required LocalLibrarySource localLibrary,
    required this._downloader,
    AuthRepository? authRepository,
  }) : _subsonic = subsonicRepository,
       _library = localLibrary,
       _auth = authRepository {
    _refreshCoordinator = HomeRefreshCoordinator(
      sections: () => refresh(true),
      local: _scanLocalLibrary,
      retry: () => _downloader.retryFailedDownloads(),
    );
    if (_subsonic.supports.randomSeed) {
      _seed = Random().nextDouble().toString();
    }
    _lastServerId = _auth?.activeServerId;
    _lastLocalFolder = _library.folder;
    _wasLocalScanning = _library.scanning;
    _settings.addListener(_onChanged);
    _auth?.addListener(_onAuthChanged);
    _library.addListener(_onLibraryChanged);
    _onChanged();

    _musicFolderSub = musicFolders.debounced.listen((_) {
      refresh(false);
    });
  }

  void _onAuthChanged() {
    if (_disposed) return;
    final current = _auth?.activeServerId;
    if (current == _lastServerId) return;
    _lastServerId = current;
    notifyListeners();
    unawaited(refresh(false));
  }

  void _onLibraryChanged() {
    if (_disposed) return;
    final folderChanged = _library.folder != _lastLocalFolder;
    final scanFinished = _wasLocalScanning && !_library.scanning;
    _lastLocalFolder = _library.folder;
    _wasLocalScanning = _library.scanning;
    if (isLocalActive) {
      notifyListeners();
      if (folderChanged || scanFinished) {
        unawaited(refresh(false));
      }
    }
  }

  Future<Result<bool>> pickLocalFolder() async {
    if (_localBusy) return const Result.ok(false);
    _localBusy = true;
    notifyListeners();
    try {
      return await _library.pickFolder();
    } finally {
      _localBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> rescanLocalFolder() async {
    if (!_library.hasFolder) return;
    try {
      await _library.scan();
    } on Exception catch (e, st) {
      Log.warn("local library rescan failed", e: e, st: st);
    }
    if (!_disposed) {
      await refresh(false);
    }
  }

  /// Regenerates the random seed when asked, then waits for every section the
  /// refresh event triggered to reload. Returns how many section loads were
  /// awaited.
  Future<int> refresh(bool refreshRandom) {
    // a refresh can land after the page was dropped: the stream is closed
    // and the notifier is disposed
    if (_disposed) return Future.value(0);
    if (refreshRandom && _subsonic.supports.randomSeed) {
      _seed = Random().nextDouble().toString();
      notifyListeners();
    }
    _refreshStream.add(refreshRandom);
    return _awaitSections();
  }

  Future<int> _awaitSections() async {
    // a broadcast stream delivers asynchronously: one microtask lets every
    // section listener register its load before the first wait
    await Future<void>.delayed(Duration.zero);
    var settled = 0;
    while (_pendingSections.isNotEmpty) {
      final pending = List<Future<void>>.of(_pendingSections);
      settled += pending.length;
      await Future.wait(pending);
    }
    return settled;
  }

  Future<ScanReport?> _scanLocalLibrary() async {
    final folder = _library.folder;
    if (folder == null || folder.isEmpty) return null;
    return await _library.scan();
  }

  /// A pull on the home page: refresh every source concurrently and complete
  /// only when all of them settled.
  Future<HomeRefreshReport> refreshAll() async {
    final report = await _refreshCoordinator.run();
    _lastReport = report;
    return report;
  }

  /// Whether a gesture is in flight.
  bool get refreshing => _refreshCoordinator.running;

  /// The last gesture's report, for the desktop proof and the log.
  HomeRefreshReport? get lastRefreshReport => _lastReport;

  HomeRefreshReport? _lastReport;

  /// The app came back to the foreground: rescan the local folders only when
  /// something in them changed since the last scan, and reload the home
  /// sections only when a scan actually ran.
  Future<void> onResumed() async {
    final bool scanned;
    try {
      scanned = await _library.scanIfChanged();
    } catch (e, st) {
      Log.warn('local library resume scan failed', e: e, st: st);
      return;
    }
    // the app can resume after the page was dropped: a scan result that lands
    // now has no refresh to feed
    if (_disposed) return;
    if (scanned) {
      await refresh(false);
    }
  }

  void _onChanged() {
    _content = _settings.selectedOptions.toList();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _musicFolderSub?.cancel();
    _settings.removeListener(_onChanged);
    _auth?.removeListener(_onAuthChanged);
    _library.removeListener(_onLibraryChanged);
    _refreshStream.close();
    super.dispose();
  }
}
