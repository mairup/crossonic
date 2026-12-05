/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:collection';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:flutter/foundation.dart';

class ServersViewModel extends ChangeNotifier {
  final AuthRepository _authRepository;

  /// Whether the app runs on the web. The local library is a native-only
  /// concept — a folder index built from SAF / dart:io — so on web its
  /// registry entry must not be offered: selecting "Local library" would
  /// activate a server that can never authenticate and strand the user on the
  /// sign-in page. Injectable (default [kIsWeb]) so the gating is testable;
  /// under `flutter_test` [kIsWeb] is a compile-time false.
  final bool isWeb;

  /// The registered servers the Servers settings page shows, read through the
  /// [AuthRepository] that owns the registry: the page never keeps a second
  /// copy, so switching or removing a server is reflected as soon as the
  /// repository notifies. On web the local-library entry is filtered out, so
  /// it is not offered — and therefore not actionable — there.
  List<ServerConfig> get servers {
    final registry = _authRepository.servers;
    if (!isWeb) return UnmodifiableListView(registry);
    return UnmodifiableListView(registry.where((server) => !server.isLocal));
  }

  String? get activeServerId => _authRepository.activeServerId;

  ServersViewModel({
    required this._authRepository,
    this.isWeb = kIsWeb,
  }) {
    _authRepository.addListener(notifyListeners);
    init();
  }

  void init() {
    Log.debug("loading server registry...");
    notifyListeners();
  }

  bool isAuthenticated(String id) => _authRepository.isServerAuthenticated(id);

  Future<void> setActive(String id) async {
    Log.debug("activating server $id");
    await _authRepository.setActiveServer(id);
  }

  Future<void> remove(String id) async {
    Log.debug("removing server $id");
    await _authRepository.removeServer(id);
  }

  @override
  void dispose() {
    _authRepository.removeListener(notifyListeners);
    super.dispose();
  }
}
