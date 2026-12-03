/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Harness self-assert for the cover-recovery device proof: the smallest thing
/// that can only pass if the device plumbing works. The app writes one line
/// into its own external files dir, the harness reads it back with adb. No app
/// code, no server, no UI.
///
/// The phase marker protocol is exercised too: the test asks for airplane mode,
/// waits until the device reports no network, asks for it back, and writes
/// 'done' so the harness stops polling.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the harness can read what the app writes on the device',
      (tester) async {
    final ext = await getExternalStorageDirectory();
    if (ext == null) {
      fail('the app has no external files dir on this device');
    }

    final evidence = File(p.join(ext.path, 'cover_recovery_evidence.txt'));
    final phase = File(p.join(ext.path, 'cover_phase.txt'));
    evidence.writeAsStringSync('', mode: FileMode.write, flush: true);
    phase.writeAsStringSync('', mode: FileMode.write, flush: true);

    void record(String line) {
      // debugPrint is forwarded through the integration-test protocol into the
      // run log; raw stdout on a device app is not captured by the runner.
      debugPrint(line);
      try {
        evidence.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
      } catch (_) {
        // Evidence is best-effort; a failed write must not fail the test.
      }
    }

    void marker(String name) {
      final line = '$name ${DateTime.now().toIso8601String()}';
      try {
        phase.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
      } catch (_) {}
      record('MARKER $line');
    }

    record('PROBE ok dir=${ext.path} time=${DateTime.now().toIso8601String()}');

    final conn = ConnectivityProbe();
    marker('airplane-request');
    final offline = await _waitFor(
      conn.offline,
      timeout: const Duration(seconds: 120),
    );
    record('PROBE airplane-on reached=$offline networks=${conn.lastResult}');

    marker('airplane-release');
    final online = await _waitFor(
      conn.online,
      timeout: const Duration(seconds: 120),
    );
    record('PROBE airplane-off reached=$online networks=${conn.lastResult}');

    marker('done');
    expect(offline, isTrue, reason: 'the harness never took the device offline');
    expect(online, isTrue, reason: 'the harness never brought the network back');
  }, timeout: const Timeout(Duration(minutes: 6)));
}

/// Reads the device's own connectivity state through the same plugin the app
/// uses, so the probe proves the harness's toggling is visible to the app.
class ConnectivityProbe {
  final _connectivity = Connectivity();
  bool lastOffline = true;
  String lastResult = 'unknown';

  ConnectivityProbe() {
    // ignore: subscription cancel of a test-scoped stream
    _connectivity.onConnectivityChanged.listen((r) {
      lastResult = r.map((e) => e.name).join('+');
      lastOffline = r.isEmpty || r.contains(ConnectivityResult.none);
    });
  }

  Future<bool> offline() async {
    final r = await _connectivity.checkConnectivity();
    lastResult = r.map((e) => e.name).join('+');
    lastOffline = r.isEmpty || r.contains(ConnectivityResult.none);
    return lastOffline;
  }

  Future<bool> online() async {
    final r = await _connectivity.checkConnectivity();
    lastResult = r.map((e) => e.name).join('+');
    lastOffline = r.isEmpty || r.contains(ConnectivityResult.none);
    return !lastOffline;
  }
}

Future<bool> _waitFor(
  Future<bool> Function() condition, {
  required Duration timeout,
  Duration interval = const Duration(milliseconds: 500),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) return true;
    await Future<void>.delayed(interval);
  }
  return await condition();
}
