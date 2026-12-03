/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/music_folder.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';

class MusicFoldersRepository extends ChangeNotifier {
  // selection is stored per server: music_folders.selected_<serverId>
  static const String _selectedKeyPrefix = "music_folders.selected_";
  static const String _legacySelectedKey = "music_folders.selected";
  static const Duration _debounceDuration = Duration(seconds: 1);

  final AuthRepository _auth;
  final SubsonicService _subsonic;
  final KeyValueRepository _keyValue;

  final Map<String, Set<int>> _selected = {};
  String? _lastActiveServerId;

  /// The selection of the active server; existing callers rely on it.
  Set<int> get selected {
    final serverId = _auth.activeServerId;
    return UnmodifiableSetView(
      serverId == null ? <int>{} : selectedFor(serverId),
    );
  }

  Set<int> selectedFor(String serverId) =>
      UnmodifiableSetView(_selected[serverId] ?? <int>{});

  final StreamController<void> _debounced = StreamController.broadcast();

  Stream<void> get debounced => _debounced.stream;

  MusicFoldersRepository({
    required AuthRepository auth,
    required this._subsonic,
    required this._keyValue,
  }) : _auth = auth,
       _lastActiveServerId = auth.activeServerId {
    auth.addListener(_onAuthChanged);
    addListener(_onChanged);
  }

  Timer? _changedDebounce;

  void _onChanged() {
    if (!_debounced.hasListener || _debounced.isClosed) return;
    _changedDebounce?.cancel();
    _changedDebounce = Timer(_debounceDuration, () {
      if (!_debounced.isClosed) _debounced.add(null);
    });
  }

  void _onAuthChanged() {
    // A single server signing out or being removed drops its own selection;
    // switching active servers also changes what `selected` returns.
    final removedIds = <String>[];
    _selected.removeWhere((serverId, _) {
      final drop = !_auth.isServerAuthenticated(serverId);
      if (drop) removedIds.add(serverId);
      return drop;
    });
    for (final serverId in removedIds) {
      unawaited(_keyValue.remove(_selectedKey(serverId)));
    }
    final activeChanged = _lastActiveServerId != _auth.activeServerId;
    _lastActiveServerId = _auth.activeServerId;
    if (removedIds.isNotEmpty || activeChanged) {
      notifyListeners();
    }
  }

  static String _selectedKey(String serverId) => "$_selectedKeyPrefix$serverId";

  String _resolveServerId(String? serverId) {
    final id = serverId ?? _auth.activeServerId;
    if (id == null) throw UnauthenticatedException();
    return id;
  }

  Future<Result<List<MusicFolder>>> getMusicFolders([String? serverId]) async {
    final server = _resolveServerId(serverId);
    final result = await _subsonic.getMusicFolders(_auth.connectionFor(server));
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
    }
    final folders = result.value.musicFolder
        .map(
          (f) => MusicFolder(
            id: f.id,
            name: f.name ?? "Unnamed folder",
            songCount: f.songCount,
          ),
        )
        .toList();

    final selection = _selected[server];
    selection?.removeWhere((id) => !folders.any((f) => f.id == id));

    return Result.ok(folders);
  }

  Future<void> load() async {
    _selected.clear();
    final legacy = await _keyValue.loadIntList(_legacySelectedKey);
    if (legacy != null) {
      final target = _auth.servers.firstWhereOrNull((s) => !s.isLocal);
      if (target != null) {
        final existing = await _keyValue.loadIntList(_selectedKey(target.id));
        if (existing == null && legacy.isNotEmpty) {
          await _keyValue.store(_selectedKey(target.id), legacy);
        }
        await _keyValue.remove(_legacySelectedKey);
      }
    }
    for (final server in _auth.servers) {
      final list = await _keyValue.loadIntList(_selectedKey(server.id));
      if (list != null && list.isNotEmpty) {
        _selected[server.id] = list.toSet();
      }
    }
    _lastActiveServerId = _auth.activeServerId;
    notifyListeners();
  }

  Future<void> setSelected(Set<int> musicFolderId, {String? serverId}) async {
    final server = _resolveServerId(serverId);
    _selected[server] = Set.of(musicFolderId);
    notifyListeners();
    await _store(server);
  }

  Future<void> select(int musicFolderId, {String? serverId}) async {
    final server = _resolveServerId(serverId);
    final selection = _selected.putIfAbsent(server, () => <int>{});
    if (!selection.add(musicFolderId)) return;
    notifyListeners();
    await _store(server);
  }

  Future<void> deselect(int musicFolderId, {String? serverId}) async {
    final server = _resolveServerId(serverId);
    final selection = _selected[server];
    if (selection == null || !selection.remove(musicFolderId)) return;
    notifyListeners();
    await _store(server);
  }

  Future<void> clear({String? serverId}) async {
    final server = _resolveServerId(serverId);
    _selected[server] = <int>{};
    notifyListeners();
    await _store(server);
  }

  Future<void> _store(String serverId) async {
    final selection = _selected[serverId];
    if (selection == null || selection.isEmpty) {
      await _keyValue.remove(_selectedKey(serverId));
      return;
    }
    await _keyValue.store(_selectedKey(serverId), selection.toList());
  }

  @override
  void dispose() {
    _changedDebounce?.cancel();
    removeListener(_onChanged);
    _auth.removeListener(_onAuthChanged);
    _debounced.close();
    super.dispose();
  }
}
