/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/database/database_recovery.dart';
import 'package:crossonic/data/services/database/db_open_failure.dart';
import 'package:crossonic/data/services/database/migration_error.dart';
import 'package:drift/drift.dart' show LazyDatabase, QueryExecutor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

// The recovery policy (card t_c63ec259): a database that fails to open is
// retried with fresh instances, then quarantined and rebuilt — the app
// never hangs and the user is never asked to clear storage by hand.

/// A database whose open fails the way a corrupt file or a wedged worker
/// does: the executor's opener throws, so the first query (the probe) fails.
Database failingDatabase([Object? error]) => Database(
  LazyDatabase(
    () async => throw error ?? StateError('file is not a database'),
  ),
);

void main() {
  setUp(() {
    DatabaseRecovery.instance.resetForTesting();
  });

  group('outcome reporting', () {
    test('only rebuilt and failed need attention', () {
      expect(
        const DatabaseRecoveryReport(
          outcome: DatabaseOpenOutcome.opened,
          attempts: 1,
        ).needsAttention,
        isFalse,
      );
      expect(
        const DatabaseRecoveryReport(
          outcome: DatabaseOpenOutcome.rebuilt,
          attempts: 3,
        ).needsAttention,
        isTrue,
      );
      expect(
        const DatabaseRecoveryReport(
          outcome: DatabaseOpenOutcome.failed,
          attempts: 3,
        ).needsAttention,
        isTrue,
      );
      expect(
        const DatabaseRecoveryReport(
          outcome: DatabaseOpenOutcome.rebuilt,
          attempts: 3,
        ).userMessage,
        isNotEmpty,
      );
      expect(
        const DatabaseRecoveryReport(
          outcome: DatabaseOpenOutcome.failed,
          attempts: 3,
        ).userMessage,
        isNotEmpty,
      );
      expect(
        const DatabaseRecoveryReport(
          outcome: DatabaseOpenOutcome.opened,
          attempts: 1,
        ).userMessage,
        isEmpty,
      );
    });

    test('no user-facing recovery message tells the user to clear storage', () {
      // Mai's approved policy (2026-12-06): app-driven reset is the only
      // acceptable path — the recovery state must never instruct the user
      // to clear app storage or touch device settings by hand.
      for (final outcome in DatabaseOpenOutcome.values) {
        final message = DatabaseRecoveryReport(
          outcome: outcome,
          attempts: 1,
        ).userMessage;
        expect(
          message.toLowerCase(),
          isNot(contains('clear')),
          reason: '$outcome message mentions clearing: $message',
        );
        expect(
          message.toLowerCase(),
          isNot(contains('storage')),
          reason: '$outcome message mentions storage: $message',
        );
      }
    });

    test('the stage backstop failure records a failed report', () {
      // When the 50s startup backstop fires, openDatabaseWithRecovery never
      // completes and records nothing — the banner would stay hidden while
      // the app runs on a fail-fast database. recordStageBackstopFailure
      // makes that branch visible too.
      DatabaseRecovery.instance.recordStageBackstopFailure();
      final report = DatabaseRecovery.instance.report;
      expect(report, isNotNull);
      expect(report!.outcome, DatabaseOpenOutcome.failed);
      expect(report.needsAttention, isTrue);
    });

    test('the stage backstop failure never overwrites a recorded report', () {
      DatabaseRecovery.instance.record(
        const DatabaseRecoveryReport(
          outcome: DatabaseOpenOutcome.rebuilt,
          attempts: 3,
        ),
      );
      DatabaseRecovery.instance.recordStageBackstopFailure();
      expect(
        DatabaseRecovery.instance.report!.outcome,
        DatabaseOpenOutcome.rebuilt,
      );
    });
  });

  group('openDatabaseWithRecovery', () {
    test('a healthy database opens on the first attempt', () async {
      var created = 0;
      var quarantineCalls = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          return Database(NativeDatabase.memory());
        },
        quarantine: (name) async {
          quarantineCalls++;
          return 'moved aside';
        },
      );

      expect(result.report.outcome, DatabaseOpenOutcome.opened);
      expect(result.report.attempts, 1);
      expect(created, 1);
      expect(quarantineCalls, 0);
      expect(DatabaseRecovery.instance.report, same(result.report));
      await result.database.close();
    });

    test('failed attempts are retried with fresh instances', () async {
      var created = 0;
      var quarantineCalls = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          if (created <= 2) return failingDatabase();
          return Database(NativeDatabase.memory());
        },
        quarantine: (name) async {
          quarantineCalls++;
          return 'moved aside';
        },
      );

      expect(result.report.outcome, DatabaseOpenOutcome.opened);
      expect(result.report.attempts, 3);
      expect(created, 3);
      expect(quarantineCalls, 0);
      await result.database.close();
    });

    test('exhausted attempts quarantine the database and rebuild', () async {
      var created = 0;
      var quarantineCalls = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          if (created <= 3) return failingDatabase();
          return Database(NativeDatabase.memory());
        },
        quarantine: (name) async {
          quarantineCalls++;
          return 'moved aside: $name';
        },
      );

      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(result.report.attempts, 3);
      expect(quarantineCalls, 1);
      expect(result.report.quarantineDetail, 'moved aside: crossonic_database');
      expect(result.report.error, isNotNull);
      expect(created, 4);
      expect(DatabaseRecovery.instance.report?.needsAttention, isTrue);
      await result.database.close();
    });

    test('a rebuild that also fails still returns a fail-fast instance', () async {
      final result = await openDatabaseWithRecovery(
        createDatabase: () => failingDatabase(),
        quarantine: (name) async => 'moved aside',
        maxAttempts: 2,
      );

      expect(result.report.outcome, DatabaseOpenOutcome.failed);
      expect(result.report.needsAttention, isTrue);
      // The degraded instance must fail fast, never hang.
      await expectLater(
        result.database.customSelect('PRAGMA user_version').get(),
        throwsA(isA<StateError>()),
      );
    });

    test('a hung open is abandoned by the attempt timeout', () async {
      var created = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          if (created <= 3) {
            // an opener that never completes: a wedged worker or isolate
            return Database(
              LazyDatabase(() => Completer<QueryExecutor>().future),
            );
          }
          return Database(NativeDatabase.memory());
        },
        quarantine: (name) async => 'moved aside',
        attemptTimeout: const Duration(milliseconds: 100),
        firstAttemptTimeout: const Duration(milliseconds: 100),
      );

      // all three attempts hung and were abandoned; the quarantine + rebuild
      // produced a working database instead of waiting forever
      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(created, 4);
      await result.database.close();
    });

    test('a slow first open completes within the migration headroom', () async {
      var created = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          // an open that needs longer than the retry timeout but less
          // than the first attempt's headroom: the migration of an
          // update on a large database
          return Database(
            LazyDatabase(() async {
              await Future<void>.delayed(const Duration(milliseconds: 120));
              return NativeDatabase.memory();
            }),
          );
        },
        attemptTimeout: const Duration(milliseconds: 50),
        firstAttemptTimeout: const Duration(seconds: 5),
      );

      // the headroom let the slow open finish on the first attempt
      // instead of abandoning it and retrying against its own lock
      expect(result.report.outcome, DatabaseOpenOutcome.opened);
      expect(result.report.attempts, 1);
      expect(created, 1);
      await result.database.close();
    });

    test('a wedged first attempt is abandoned at the headroom budget and the retry follows', () async {
      var created = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          if (created == 1) {
            return Database(
              LazyDatabase(() => Completer<QueryExecutor>().future),
            );
          }
          return Database(NativeDatabase.memory());
        },
        attemptTimeout: const Duration(milliseconds: 80),
        firstAttemptTimeout: const Duration(milliseconds: 100),
        backoff: Duration.zero,
      );

      expect(result.report.outcome, DatabaseOpenOutcome.opened);
      expect(result.report.attempts, 2);
      expect(created, 2);
      await result.database.close();
    });

    test('a quarantine failure does not strand the startup', () async {
      var created = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          if (created <= 3) return failingDatabase();
          return Database(NativeDatabase.memory());
        },
        quarantine: (name) async => throw StateError('permission denied'),
      );

      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(result.report.quarantineDetail, contains('quarantine failed'));
      await result.database.close();
    });
  });

  group('real database files', () {
    test('a corrupt database file is quarantined and rebuilt', () async {
      final dir = await Directory.systemTemp.createTemp('db_recovery_test');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/crossonic_database.sqlite');
      // garbage bytes: not a SQLite database
      await file.writeAsBytes(List.filled(4096, 0x42));

      var quarantineCalls = 0;
      final result = await openDatabaseWithRecovery(
        createDatabase: () => Database(NativeDatabase(file)),
        quarantine: (name) async {
          quarantineCalls++;
          if (file.existsSync()) {
            await file.rename('${file.path}.corrupt-test');
            return 'moved aside';
          }
          return null;
        },
        maxAttempts: 2,
      );

      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(result.report.failure?.kind, DatabaseOpenFailureKind.corruptFile);
      expect(quarantineCalls, 1);
      // the corrupt state survives for forensics, the fresh database is valid
      expect(File('${file.path}.corrupt-test').existsSync(), isTrue);
      final rows = await result.database
          .customSelect('PRAGMA user_version')
          .get();
      // 20 = the app's current schemaVersion
      expect(rows.first.data['user_version'], 20);
      await result.database.close();
    });

    test('a database from the future (unknown version) is rebuilt', () async {
      final dir = await Directory.systemTemp.createTemp('db_recovery_test');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/crossonic_database.sqlite');
      // a valid SQLite file stamped with a version the app does not know
      final seed = Database(NativeDatabase(file));
      await seed.customStatement('PRAGMA user_version = 99');
      await seed.close();

      final result = await openDatabaseWithRecovery(
        createDatabase: () => Database(NativeDatabase(file)),
        quarantine: (name) async {
          if (file.existsSync()) {
            await file.rename('${file.path}.corrupt-test');
            return 'moved aside';
          }
          return null;
        },
        maxAttempts: 2,
      );

      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      // drift refuses to guess a downgrade: runMigrationSteps throws when
      // the stored version is newer than the app's schema. The migration
      // strategy wraps chain failures (downgrades included) as
      // DatabaseMigrationError, so the report carries the wrapper with the
      // StateError as its cause — the classifier's downgrade check still
      // wins, as asserted below.
      expect(
        result.report.error,
        isA<DatabaseMigrationError>()
            .having((e) => e.isDowngrade, 'isDowngrade', isTrue)
            .having((e) => e.cause, 'cause', isA<StateError>()),
      );
      expect(result.report.failure?.kind, DatabaseOpenFailureKind.unknownSchema);
      expect(result.report.failure?.schemaVersionOnDisk, 99);
      final rows = await result.database
          .customSelect('PRAGMA user_version')
          .get();
      expect(rows.first.data['user_version'], 20);
      await result.database.close();
    });
  });
}