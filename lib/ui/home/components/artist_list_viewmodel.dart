/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/ui/home/components/data_source.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

class HomeArtistListViewModel extends ChangeNotifier {
  final HomeComponentDataSource<Artist> _dataSource;

  List<Artist>? _artists;
  List<Artist> get artists => _artists ?? [];

  FetchStatus _status = FetchStatus.initial;
  FetchStatus get status => _status;

  StreamSubscription? _refreshStreamSub;
  final HomeViewModel _homeViewModel;

  bool _disposed = false;

  HomeArtistListViewModel({
    required this._dataSource,
    Stream? refreshStream,
    required this._homeViewModel,
  }) {
    load().then((_) {
      // the page can be popped before the first load settles, and dispose then
      // has no subscription to cancel: subscribing afterwards would leave a
      // listener on the home refresh stream that outlives the view model
      if (_disposed) return;
      _refreshStreamSub = refreshStream?.listen(
        (_) => _homeViewModel.trackSectionRefresh(load()),
      );
    });
  }

  Future<void>? _loading;

  /// Reloads the list. A reload that arrives while one is running joins it
  /// instead of being dropped: the pull gesture waits on this future, so a
  /// dropped refresh would end the gesture before the data arrived.
  Future<void> load() {
    final running = _loading;
    if (running != null) return running;
    final future = _load();
    _loading = future;
    return future.whenComplete(() {
      if (identical(_loading, future)) _loading = null;
    });
  }

  Future<void> _load() async {
    if (_status != FetchStatus.success) {
      _status = FetchStatus.loading;
      _artists = null;
      notifyListeners();
    }

    // cold start with an empty local index: wait for the scan to commit
    // before reading, so a folder with pre-existing music is not shown as an
    // empty home; a populated index resolves immediately
    await _homeViewModel.initialLoad;
    // the page can be gone by now: notifying a disposed ChangeNotifier throws
    // and there is nothing left to show the result to
    if (_disposed) return;

    final result = await _dataSource.get(20, seed: _homeViewModel.seed);
    // the page can be gone by now: notifying a disposed ChangeNotifier throws
    // and there is nothing left to show the result to
    if (_disposed) return;
    switch (result) {
      case Err():
        _status = FetchStatus.failure;
      case Ok():
        _status = FetchStatus.success;
        _artists = result.value.toList();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshStreamSub?.cancel();
    super.dispose();
  }
}
