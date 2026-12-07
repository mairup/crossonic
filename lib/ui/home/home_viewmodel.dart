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
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/home/home_refresh_coordinator.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:flutter/foundation.dart';

class HomeViewModel extends ChangeNotifier {
  final HomeLayoutSettings _settings;
  final SubsonicRepository _subsonic;
  final MultiSourceLibrary _multiSource;
  final SyncViewModel _sync;
  final LocalLibrarySource _library;
  final SongDownloader _downloader;

  /// The home snapshot cache, for stamping the servers when a rescan pass
  /// starts: their libraries may have changed, so the snapshots computed
  /// before it are invalid. Optional — without it the home simply never
  /// invalidates on server rescans.
  final HomeSnapshotStore? _snapshotStore;

  final StreamController<bool> _refreshStream = StreamController.broadcast();
  Stream<bool> get refreshStream => _refreshStream.stream;

  List<HomeContentOption> _content = [];
  List<HomeContentOption> get content => _content;

  String? _seed;
  String? get seed => _seed;

  /// Whether the user has picked a music folder for the local library. A fresh
  /// install has none: the folder the app creates for itself is the default,
  /// not a folder the user picked, so only a non-default folder counts.
  bool get folderConfigured =>
      _sync.localSyncSupported && _sync.syncFolderIsDefault == false;

  /// Whether the home page should ask the user to pick a music folder. Only a
  /// platform that has a local library can pick one; on web the card would sit
  /// at the top of home forever, since there is nothing to configure.
  bool get showFirstRunFolderCard =>
      _sync.localSyncSupported && !folderConfigured;

  StreamSubscription? _musicFolderSub;

  late final HomeRefreshCoordinator _refreshCoordinator;

  final Set<Future<void>> _pendingSections = {};

  bool _disposed = false;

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
    required MultiSourceLibrary multiSourceLibrary,
    required MusicFoldersRepository musicFolders,
    required this._sync,
    required LocalLibrarySource localLibrary,
    required SongDownloader downloader,
    this._snapshotStore,
  }) : _subsonic = subsonicRepository,
       _multiSource = multiSourceLibrary,
       _library = localLibrary,
       _downloader = downloader {
    _refreshCoordinator = HomeRefreshCoordinator(
      sections: () => refresh(true),
      local: _scanLocalLibrary,
      servers: _rescanServersStamped,
      retry: () => _downloader.retryFailedDownloads(),
    );
    // the cold-start gate runs from construction, before the first section
    // load reads: an empty index with a configured folder scans first
    initialLoad = _ensureLocalIndex();
    if (_subsonic.supports.randomSeed) {
      _seed = Random().nextDouble().toString();
    }
    _settings.addListener(_onChanged);
    _onChanged();

    _sync.addListener(notifyListeners);

    _musicFolderSub = musicFolders.debounced.listen((_) {
      refresh(false);
    });
  }

  /// Regenerates the random seed when asked, then waits for every section the
  /// refresh event triggered to reload. Returns how many section loads were
  /// awaited.
  Future<int> refresh(bool refreshRandom) {
    // a refresh can land after the page was dropped (the resume hook in
    // MainPage reaches this through a static reference, so it outlives the
    // page): the stream is closed and the notifier is disposed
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

  /// A rescan pass over every server, with the home snapshot stamps taken
  /// first: the pass means the servers' indexes are being rebuilt, so the
  /// snapshots computed before it are invalid from now on. The stamping is
  /// best-effort — a failure is logged and the rescans run anyway, because a
  /// stale snapshot costs one extra refresh, while a skipped rescan costs
  /// real content.
  Future<int> _rescanServersStamped() async {
    try {
      await _snapshotStore?.noteRescanPass();
    } catch (e, st) {
      Log.debug("home: server rescan stamps failed", e: e, st: st);
    }
    return _subsonic.rescanServers();
  }

  /// The cold-start gate the first section load waits for: when the local
  /// folder is configured but the index holds no rows, the local scan runs
  /// before the sections read, so a folder with pre-existing music is not
  /// shown as an empty home. A populated index (or no folder) resolves
  /// immediately — first paint is not blocked on a folder walk. The scan is
  /// best-effort: a failure is logged and the sections load with whatever
  /// the sources returned; the next resume or pull asks again.
  ///
  /// Started eagerly in the constructor: the scan then coalesces with the
  /// resume check's fingerprint-gated scan through the library's in-flight
  /// scan slot, so a cold start walks the folder once, not twice.
  late final Future<void> initialLoad;

  Future<void> _ensureLocalIndex() async {
    final folder = _library.folder;
    if (folder == null || folder.isEmpty) return;
    if (_library.hasIndexedSongs) return;
    try {
      await _library.scan();
    } catch (e, st) {
      Log.debug("home cold start: local scan failed", e: e, st: st);
    }
  }

  /// A pull on the home page: refresh every source concurrently and complete
  /// only when all of them settled.
  Future<HomeRefreshReport> refreshAll() async {
    // a gesture retries every source: drop the cached unreachable verdicts
    // so a server that came back is read again instead of skipped
    _multiSource.clearUnreachableVerdicts();
    final report = await _refreshCoordinator.run();
    _lastReport = report;
    return report;
  }

  /// Whether a gesture is in flight.
  bool get refreshing => _refreshCoordinator.running;

  /// The last gesture's report, for the desktop proof and the log.
  HomeRefreshReport? get lastRefreshReport => _lastReport;

  HomeRefreshReport? _lastReport;

  /// The app came back to the foreground: rescan every registered source —
  /// the real servers get a rescan started, the local folder only when
  /// something in it changed since the last scan — and reload the home
  /// sections only when a source actually did work.
  Future<void> onResumed() async {
    // resume retries every source too: clear the cached unreachable verdicts
    // before the rescans and the section reloads kick off
    _multiSource.clearUnreachableVerdicts();
    // kick the server rescans and the fingerprint-gated folder check off
    // concurrently: a resume must reach every source, not just the folder
    final servers = _rescanServersStamped();
    var scanned = false;
    try {
      scanned = await _library.scanIfChanged();
    } catch (e, st) {
      // the resume hook is fire-and-forget: a failed check must be logged,
      // not die silently. The fingerprint is only recorded after a
      // successful scan, so the next resume or pull asks again.
      Log.debug("home resume: local scan failed", e: e, st: st);
    }
    var started = 0;
    try {
      started = await servers;
    } catch (e, st) {
      Log.debug("home resume: server rescan failed", e: e, st: st);
    }
    // the app can resume after the page was dropped: a scan result that lands
    // now has no refresh to feed
    if (_disposed) return;
    if (scanned || started > 0) {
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
    _sync.removeListener(notifyListeners);
    _refreshStream.close();
    super.dispose();
  }
}
