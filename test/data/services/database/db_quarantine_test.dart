/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/services/database/db_quarantine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Card t_0048f531: the quarantine must rename the stored database (and its
// WAL/SHM companions) aside with a timestamped name — never delete — and the
// returned detail must carry the FULL quarantine paths so the recovery log
// can point at the preserved state for forensics.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('db_quarantine_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel("plugins.flutter.io/path_provider"),
          (call) => call.method == 'getApplicationSupportDirectory'
              ? Future.value(tempDir.path)
              : Future.value(null),
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel("plugins.flutter.io/path_provider"),
          null,
        );
    tempDir.deleteSync(recursive: true);
  });

  test('renames the database and its sidecars aside with full paths', () async {
    final base = '${tempDir.path}/crossonic_database.sqlite';
    final files = {
      base: 'main-bytes',
      '$base-wal': 'wal-bytes',
      '$base-shm': 'shm-bytes',
    };
    for (final entry in files.entries) {
      await File(entry.key).writeAsString(entry.value);
    }

    final detail = await quarantineDriftDatabase('crossonic_database');

    expect(detail, isNotNull);
    // The original paths are gone ...
    for (final path in files.keys) {
      expect(File(path).existsSync(), isFalse, reason: '$path survived');
    }
    // ... and the content survives under timestamped quarantine names.
    final quarantined = tempDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.corrupt-'))
        .toList();
    expect(quarantined, hasLength(3));
    final contents = quarantined.map((f) => f.readAsStringSync()).toSet();
    expect(contents, containsAll(files.values));
    // The detail names the FULL quarantine paths, not just basenames.
    for (final f in quarantined) {
      expect(detail, contains(f.path));
    }
    // Every quarantined name carries the same timestamp stamp.
    final stamps = quarantined
        .map((f) => f.path.split('.corrupt-').last)
        .toSet();
    expect(stamps, hasLength(1));
    expect(int.tryParse(stamps.single), isNotNull);
  });

  test('reports when no database files exist', () async {
    final detail = await quarantineDriftDatabase('crossonic_database');
    expect(detail, contains('no database files found'));
    expect(detail, contains(tempDir.path));
  });
}