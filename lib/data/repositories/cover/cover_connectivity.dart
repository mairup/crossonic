/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

/// The connectivity bits the cover retry logic needs, so tests can drive it
/// with a fake instead of the platform plugin.
abstract class ConnectivitySource {
  Stream<List<ConnectivityResult>> get onConnectivityChanged;
  Future<List<ConnectivityResult>> checkConnectivity();
}

/// [Connectivity] already has this shape.
class SystemConnectivitySource implements ConnectivitySource {
  final Connectivity _connectivity = Connectivity();

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _connectivity.onConnectivityChanged;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() =>
      _connectivity.checkConnectivity();
}

/// Re-runs failed cover loads when the network comes back. A cover that fails
/// offline would otherwise sit on the placeholder until the widget is rebuilt.
class CoverRetryBus {
  final Map<String, void Function()> _retries = {};
  late final StreamSubscription<List<ConnectivityResult>> _subscription;

  CoverRetryBus(ConnectivitySource source) {
    _subscription = source.onConnectivityChanged.listen((result) {
      if (result.isEmpty || result.contains(ConnectivityResult.none)) return;
      for (final retry in _retries.values.toList()) {
        retry();
      }
    });
  }

  void register(String key, void Function() retry) {
    _retries[key] = retry;
  }

  void unregister(String key) {
    _retries.remove(key);
  }

  void dispose() {
    _subscription.cancel();
    _retries.clear();
  }
}
