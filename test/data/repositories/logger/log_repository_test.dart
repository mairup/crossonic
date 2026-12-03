/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/logger/log_message.dart';
import 'package:crossonic/data/repositories/logger/log_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

/// Persisted logs must survive being written from inside a database
/// transaction: the debounce timer inherits the caller's zone, drift resolves
/// its connection from that zone, and the flush would otherwise run on a
/// transaction executor that has already been closed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late Database db;
  late LogRepository repo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('crossonic_log_test');
    // the isolated connection is the production one: a write against a closed
    // transaction throws there instead of silently succeeding
    db = Database(
      NativeDatabase.createInBackground(File('${dir.path}/db.sqlite')),
    );
    repo = LogRepository();
    Log.init(repo, MethodChannelService());
    await repo.enablePersistence(db);
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  LogMessage message(String text) => LogMessage(
    sessionStartTime: DateTime.now(),
    time: DateTime.now(),
    level: Level.trace,
    tag: 'test',
    message: text,
    exception: null,
    stackTrace: '',
  );

  test('a buffered log written inside a transaction is persisted', () async {
    // store() inside the transaction schedules the debounce timer in the
    // transaction's zone; the transaction closes before that timer fires
    await db.transaction(() async {
      await repo.store(message('written inside a transaction'));
    });

    await Future<void>.delayed(const Duration(seconds: 3));

    final rows = await db.select(db.logMessageTable).get();
    expect(
      rows.map((r) => r.message),
      contains('written inside a transaction'),
      reason: "the log flush must not run on the caller's transaction",
    );
  });
}
