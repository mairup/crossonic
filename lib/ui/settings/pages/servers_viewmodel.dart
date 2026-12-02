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

/// The registered servers the Servers settings page shows, read through the
/// [AuthRepository] that owns the registry: the page never keeps a second
/// copy, so switching or removing a server is reflected as soon as the
/// repository notifies.
class ServersViewModel extends ChangeNotifier {
  final AuthRepository _authRepository;

  List<ServerConfig> get servers =>
      UnmodifiableListView(_authRepository.servers);

  String? get activeServerId => _authRepository.activeServerId;

  ServersViewModel({required this._authRepository}) {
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
