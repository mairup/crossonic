/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:math';

import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:flutter/foundation.dart';

class HomeViewModel extends ChangeNotifier {
  final HomeLayoutSettings _settings;
  final SubsonicRepository _subsonic;
  final SyncViewModel _sync;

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

  StreamSubscription? _musicFolderSub;

  HomeViewModel({
    required this._settings,
    required SubsonicRepository subsonicRepository,
    required MusicFoldersRepository musicFolders,
    required this._sync,
  }) : _subsonic = subsonicRepository {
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

  void refresh(bool refreshRandom) async {
    if (refreshRandom && _subsonic.supports.randomSeed) {
      _seed = Random().nextDouble().toString();
      notifyListeners();
    }
    _refreshStream.add(refreshRandom);
  }

  void _onChanged() {
    _content = _settings.selectedOptions.toList();
    notifyListeners();
  }

  @override
  void dispose() {
    _musicFolderSub?.cancel();
    _settings.removeListener(_onChanged);
    _sync.removeListener(notifyListeners);
    _refreshStream.close();
    super.dispose();
  }
}
