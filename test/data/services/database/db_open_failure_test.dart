/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/database/database_recovery.dart';
import 'package:crossonic/data/services/database/db_open_failure.dart';
import 'package:drift/drift.dart' show LazyDatabase, QueryExecutor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

// The open-path contract (card t_e197b465): every failure is classified into
// a typed kind, attempts are separated by a short backoff, and the overall
// budget is a hard ceiling — a hung open must produce a typed failure, never
// a hang.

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

  group('classifyDatabaseOpenFailure', () {
    test('a hung open classifies as timedOut', () {
      final failure = classifyDatabaseOpenFailure(TimeoutException('open'));
      expect(failure.kind, DatabaseOpenFailureKind.timedOut);
      expect(failure.cause, isA<TimeoutException>());
      expect(failure.schemaVersionOnDisk, isNull);
    });

    test('a refused downgrade classifies as unknownSchema with the stored version', () {
      final failure = classifyDatabaseOpenFailure(
        StateError(
          'runMigrationSteps was asked to downgrade from versions 99 to 19. '
          'Migration steps can only upgrade. This might happen if users '
          'downgrade app versions.',
        ),
      );
      expect(failure.kind, DatabaseOpenFailureKind.unknownSchema);
      expect(failure.schemaVersionOnDisk, 99);
    });

    test('a not-a-database file classifies as corruptFile', () {
      expect(
        classifyDatabaseOpenFailure(StateError('file is not a database')).kind,
        DatabaseOpenFailureKind.corruptFile,
      );
    });

    test('a malformed image classifies as corruptFile', () {
      expect(
        classifyDatabaseOpenFailure(
          StateError('database disk image is malformed'),
        ).kind,
        DatabaseOpenFailureKind.corruptFile,
      );
    });

    test('lock and IO errors classify as transientIo', () {
      for (final message in [
        'database is locked',
        'database is busy',
        'disk I/O error',
        'unable to open database file',
      ]) {
        expect(
          classifyDatabaseOpenFailure(StateError(message)).kind,
          DatabaseOpenFailureKind.transientIo,
          reason: message,
        );
      }
    });

    test('a probe version mismatch classifies as migrationFailed with the found version', () {
      final failure = classifyDatabaseOpenFailure(
        StateError('database is at schema version 13, expected 21'),
      );
      expect(failure.kind, DatabaseOpenFailureKind.migrationFailed);
      expect(failure.schemaVersionOnDisk, 13);
    });

    test('a wrapped DatabaseMigrationError classifies as migrationFailed', () {
      // The migration strategy (card t_1b9aa6c2) wraps every upgrade-chain
      // failure in DatabaseMigrationError, whose toString names the version
      // range: 'Database migration 13→20 failed: <cause>'. The classifier
      // keys off the message so it also works when the web worker has
      // serialized the error down to a string.
      final failure = classifyDatabaseOpenFailure(
        StateError(
          'Database migration 13→20 failed: Bad state: No element',
        ),
      );
      expect(failure.kind, DatabaseOpenFailureKind.migrationFailed);
      expect(failure.schemaVersionOnDisk, 13);
    });

    test('a wrapped downgrade stays unknownSchema, not migrationFailed', () {
      // The more specific downgrade check must win over the generic
      // migration wrapper: a future-version database is an unknown schema,
      // not a failed migration.
      final failure = classifyDatabaseOpenFailure(
        StateError(
          'Database migration 99→21 failed: Bad state: runMigrationSteps '
          'was asked to downgrade from versions 99 to 21.',
        ),
      );
      expect(failure.kind, DatabaseOpenFailureKind.unknownSchema);
      expect(failure.schemaVersionOnDisk, 99);
    });

    test('web worker errors arrive as strings and classify by message', () {
      // drift's wasm worker serializes open errors down to their toString(),
      // so the classifier must work on plain strings too.
      expect(
        classifyDatabaseOpenFailure('file is not a database').kind,
        DatabaseOpenFailureKind.corruptFile,
      );
      expect(
        classifyDatabaseOpenFailure('SqliteException(5): database is locked')
            .kind,
        DatabaseOpenFailureKind.transientIo,
      );
    });

    test('unknown errors classify as unclassified and keep the cause', () {
      final error = StateError('boom');
      final stack = StackTrace.current;
      final failure = classifyDatabaseOpenFailure(error, stackTrace: stack);
      expect(failure.kind, DatabaseOpenFailureKind.unclassified);
      expect(failure.cause, same(error));
      expect(failure.stackTrace, same(stack));
      expect(failure.schemaVersionOnDisk, isNull);
    });
  });

  group('retry budget', () {
    test('attempts are separated by a short backoff', () async {
      final stopwatch = Stopwatch()..start();
      final result = await openDatabaseWithRecovery(
        createDatabase: failingDatabase,
        quarantine: (name) async => 'moved aside',
        backoff: const Duration(milliseconds: 50),
        maxAttempts: 3,
      );
      stopwatch.stop();

      expect(result.report.outcome, DatabaseOpenOutcome.failed);
      // two backoff gaps: 50ms after attempt 1, 100ms after attempt 2
      expect(
        stopwatch.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 150)),
      );
      expect(result.report.failure?.kind, DatabaseOpenFailureKind.corruptFile);
    });

    test('the overall timeout is a hard ceiling even when attempts hang', () async {
      var created = 0;
      var quarantineCalls = 0;
      final stopwatch = Stopwatch()..start();
      final result = await openDatabaseWithRecovery(
        createDatabase: () {
          created++;
          // an opener that never completes: a wedged worker or isolate
          return Database(
            LazyDatabase(() => Completer<QueryExecutor>().future),
          );
        },
        quarantine: (name) async {
          quarantineCalls++;
          return 'moved aside';
        },
        attemptTimeout: const Duration(seconds: 10),
        overallTimeout: const Duration(milliseconds: 300),
      );
      stopwatch.stop();

      // the first attempt is cut off by the remaining budget; the budget is
      // exhausted before quarantine/rebuild — a typed failure, never a hang
      expect(result.report.outcome, DatabaseOpenOutcome.failed);
      expect(result.report.failure?.kind, DatabaseOpenFailureKind.timedOut);
      expect(created, 1);
      expect(quarantineCalls, 0);
      expect(result.report.quarantineDetail, contains('budget exhausted'));
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
      // the degraded instance fails fast
      await expectLater(
        result.database.customSelect('PRAGMA user_version').get(),
        throwsA(isA<StateError>()),
      );
    });

    test('a successful open records no failure', () async {
      final result = await openDatabaseWithRecovery(
        createDatabase: () => Database(NativeDatabase.memory()),
      );
      expect(result.report.outcome, DatabaseOpenOutcome.opened);
      expect(result.report.failure, isNull);
      await result.database.close();
    });
  });
}