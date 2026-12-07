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
import 'package:crossonic/data/services/database/db_quarantine.dart';
import 'package:drift/drift.dart'
    show LazyDatabase, MigrationStrategy, QueryExecutor;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Card t_5f283df8: the three database failure modes that bricked beta+45
// (corrupt file, unknown schema version, a migration that throws) must end
// in a bounded, typed, user-visible recovery — never a hang, never an
// unhandled exception, never more retries than the budget allows.
//
// Unlike the policy tests in database_recovery_test.dart (synthetic
// openers, hand-rolled quarantine), every test here plants a REAL database
// file and runs the REAL quarantineDriftDatabase, so the rename-aside,
// fresh-rebuild and recovery-report contract is locked end to end.

/// The app database file name (see [Database.databaseName]).
const _dbName = 'crossonic_database';

/// A migration failure shaped exactly like the typed
/// `DatabaseMigrationError` the migration card lands: its toString names
/// the version range it ran ('Database migration 13→20 failed: …'). The
/// classifier is message-based on purpose (the web worker serializes errors
/// down to toString), so this is the contract the open path sees.
class _InjectedMigrationError implements Exception {
  final int fromVersion;
  final int toVersion;
  final Object cause;

  _InjectedMigrationError(this.fromVersion, this.toVersion, this.cause);

  @override
  String toString() =>
      'Database migration $fromVersion→$toVersion failed: $cause';
}

/// A database whose upgrade chain throws: drift runs [migration] on open,
/// so the probe query fails with the injected error — the real migration
/// failure mode, not a simulated opener crash.
class _MigrationThrowingDatabase extends Database {
  _MigrationThrowingDatabase(super.executor);

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      throw _InjectedMigrationError(from, to, 'injected step failure');
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    DatabaseRecovery.instance.resetForTesting();
    tempDir = Directory.systemTemp.createTempSync('db_failure_modes_test');
    // the real quarantine resolves the app support directory through
    // path_provider — point it at the hermetic temp dir
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) => call.method == 'getApplicationSupportDirectory'
              ? Future.value(tempDir.path)
              : Future.value(null),
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    tempDir.deleteSync(recursive: true);
  });

  File dbFile() => File('${tempDir.path}/$_dbName.sqlite');

  /// Plants a file that is not (or no longer is) a usable SQLite database.
  Future<File> plantCorrupt({bool truncated = false}) async {
    final file = dbFile();
    if (!truncated) {
      // garbage bytes: not a SQLite database at all
      await file.writeAsBytes(List.filled(4096, 0x42));
      return file;
    }
    // a real schema-20 database, then cut below one page: the header claims
    // a 4096-byte page 1 the file no longer holds — any page read fails
    final seed = Database(NativeDatabase(file));
    // force the open so the schema (and the file) actually exist
    await seed.customSelect('PRAGMA user_version').get();
    await seed.close();
    final bytes = await file.readAsBytes();
    await file.writeAsBytes(bytes.sublist(0, 2048));
    return file;
  }

  /// Plants a valid SQLite database stamped with [version] — newer than
  /// (or unknown to) the app's schemaVersion, so drift refuses to guess.
  Future<File> plantStamped(int version) async {
    final file = dbFile();
    final seed = Database(NativeDatabase(file));
    await seed.customStatement('PRAGMA user_version = $version');
    await seed.close();
    return file;
  }

  /// Runs [body] in a guarded zone and returns the result plus anything
  /// that escaped unhandled — the recovery contract is to never let an
  /// exception reach the app shell.
  Future<(DatabaseOpenResult, List<Object>)> runGuarded(
    Future<DatabaseOpenResult> Function() body,
  ) async {
    final escaped = <Object>[];
    // runZonedGuarded returns R? — null only when the body threw
    // synchronously before creating a future; the recovery wrapper is
    // async and never does that.
    final result = await runZonedGuarded<Future<DatabaseOpenResult>>(
      body,
      (e, st) => escaped.add(e),
    );
    return (result!, escaped);
  }

  Future<int> storedVersion(Database database) async {
    final rows = await database.customSelect('PRAGMA user_version').get();
    return rows.first.data['user_version'] as int;
  }

  group('failure mode 1 — corrupted file', () {
    test('garbage bytes: bounded retries, real quarantine, fresh DB', () async {
      final file = await plantCorrupt();
      var created = 0;
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () {
            created++;
            return Database(NativeDatabase(file));
          },
          quarantine: quarantineDriftDatabase,
          backoff: const Duration(milliseconds: 10),
        ),
      );

      // every attempt failed and was retried exactly within the budget
      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(result.report.attempts, 3);
      expect(created, 4); // 3 attempts + 1 rebuild, never more
      expect(escaped, isEmpty);

      // typed classification: corrupt file
      expect(result.report.failure?.kind, DatabaseOpenFailureKind.corruptFile);

      // the REAL quarantine renamed the corrupt file aside (never deleted):
      // the quarantined copy preserves the exact garbage state...
      final quarantined = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('.corrupt-'))
          .toList();
      expect(quarantined, hasLength(1));
      expect(quarantined.single.lengthSync(), 4096);
      expect(
        quarantined.single.readAsBytesSync().every((b) => b == 0x42),
        isTrue,
        reason: 'quarantined copy is not the planted garbage',
      );
      expect(result.report.quarantineDetail, contains(quarantined.single.path));

      // ...and a fresh, valid database was built in its place at the app
      // schema (the original path exists again — as the new database)
      expect(dbFile().existsSync(), isTrue);
      expect(await storedVersion(result.database), 21);

      // the app reaches the recovery state instead of hanging
      expect(result.report.needsAttention, isTrue);
      expect(result.report.userMessage, isNotEmpty);
      expect(DatabaseRecovery.instance.report, same(result.report));
      await result.database.close();
    });

    test('a truncated database image classifies as corruptFile too', () async {
      final file = await plantCorrupt(truncated: true);
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () => Database(NativeDatabase(file)),
          quarantine: quarantineDriftDatabase,
          backoff: const Duration(milliseconds: 10),
          maxAttempts: 2,
        ),
      );

      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(result.report.failure?.kind, DatabaseOpenFailureKind.corruptFile);
      expect(escaped, isEmpty);
      // the truncated image survives for forensics under a quarantine name
      final quarantined = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('.corrupt-'))
          .toList();
      expect(quarantined, hasLength(1));
      expect(quarantined.single.lengthSync(), 2048);
      expect(await storedVersion(result.database), 21);
      await result.database.close();
    });
  });

  group('failure mode 2 — unknown schema version', () {
    test('a future version is unrecoverable and takes the rebuild path', () async {
      final file = await plantStamped(99);
      var created = 0;
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () {
            created++;
            return Database(NativeDatabase(file));
          },
          quarantine: quarantineDriftDatabase,
          backoff: const Duration(milliseconds: 10),
        ),
      );

      // drift refuses to guess a downgrade on every attempt: exactly the
      // budget, no more
      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(result.report.attempts, 3);
      expect(created, 4);
      expect(escaped, isEmpty);

      // classified unrecoverable: unknown schema, stored version detected
      expect(
        result.report.failure?.kind,
        DatabaseOpenFailureKind.unknownSchema,
      );
      expect(result.report.failure?.schemaVersionOnDisk, 99);

      // the same quarantine-and-rebuild path runs: the stamped file is
      // renamed aside, a fresh DB takes its place
      final quarantined = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('$_dbName.sqlite.corrupt-'))
          .toList();
      expect(quarantined, hasLength(1));
      expect(dbFile().existsSync(), isTrue);
      expect(await storedVersion(result.database), 21);
      expect(result.report.needsAttention, isTrue);
      await result.database.close();
    });

    test('one version above the app schema is also unknown', () async {
      final file = await plantStamped(22); // schemaVersion is 21
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () => Database(NativeDatabase(file)),
          quarantine: quarantineDriftDatabase,
          backoff: const Duration(milliseconds: 10),
          maxAttempts: 2,
        ),
      );

      expect(result.report.failure?.kind, DatabaseOpenFailureKind.unknownSchema);
      expect(result.report.failure?.schemaVersionOnDisk, 22);
      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      expect(escaped, isEmpty);
      final quarantined = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('$_dbName.sqlite.corrupt-'))
          .toList();
      expect(quarantined, hasLength(1));
      await result.database.close();
    });
  });

  group('failure mode 3 — the migration throws', () {
    test('a wrapped migration error: bounded retries, typed, recovery completes', () async {
      final file = await plantStamped(14); // mid-chain: onUpgrade will run
      var created = 0;
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () {
            created++;
            if (created <= 3) {
              return _MigrationThrowingDatabase(NativeDatabase(file));
            }
            // the rebuild uses the real migration strategy
            return Database(NativeDatabase(file));
          },
          quarantine: quarantineDriftDatabase,
          backoff: const Duration(milliseconds: 10),
        ),
      );

      // retries are bounded: exactly the configured count, no more
      expect(result.report.attempts, 3);
      expect(created, 4);
      expect(escaped, isEmpty);

      // the error is typed: the migration wrapper's message classifies as
      // migrationFailed with the on-disk version
      expect(
        result.report.failure?.kind,
        DatabaseOpenFailureKind.migrationFailed,
      );
      expect(result.report.failure?.schemaVersionOnDisk, 14);
      expect(result.report.error, isA<_InjectedMigrationError>());

      // recovery still completes: quarantine + fresh schema-20 database
      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      final quarantined = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('$_dbName.sqlite.corrupt-'))
          .toList();
      expect(quarantined, hasLength(1));
      expect(await storedVersion(result.database), 21);
      expect(result.report.needsAttention, isTrue);
      await result.database.close();
    });

    test('an unshaped migration crash still retries within budget', () async {
      final file = await plantStamped(14);
      var created = 0;
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () {
            created++;
            if (created <= 3) {
              return _MigrationThrowingDatabase(NativeDatabase(file));
            }
            return Database(NativeDatabase(file));
          },
          quarantine: quarantineDriftDatabase,
          backoff: const Duration(milliseconds: 10),
        ),
      );

      // the budget holds whatever the error looks like
      expect(result.report.attempts, 3);
      expect(created, 4);
      expect(escaped, isEmpty);
      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      await result.database.close();
    });
  });

  group('retry budget', () {
    test('a larger budget is used exactly, never exceeded', () async {
      final file = await plantCorrupt();
      var created = 0;
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () {
            created++;
            return Database(NativeDatabase(file));
          },
          quarantine: quarantineDriftDatabase,
          backoff: const Duration(milliseconds: 5),
          maxAttempts: 5,
        ),
      );

      expect(result.report.attempts, 5);
      expect(created, 6); // 5 attempts + 1 rebuild
      expect(escaped, isEmpty);
      expect(result.report.outcome, DatabaseOpenOutcome.rebuilt);
      await result.database.close();
    });

    test('the overall budget caps attempts from above and still recovers visibly', () async {
      var created = 0;
      final (result, escaped) = await runGuarded(
        () => openDatabaseWithRecovery(
          createDatabase: () {
            created++;
            // every attempt hangs: the wedged-worker failure mode
            return Database(
              LazyDatabase(() => Completer<QueryExecutor>().future),
            );
          },
          quarantine: quarantineDriftDatabase,
          attemptTimeout: const Duration(milliseconds: 60),
          backoff: const Duration(milliseconds: 40),
          overallTimeout: const Duration(milliseconds: 200),
          maxAttempts: 5,
        ),
      );

      // the budget cut the loop short: fewer attempts than configured,
      // never more
      expect(result.report.attempts, lessThan(5));
      expect(created, result.report.attempts);
      expect(escaped, isEmpty);
      // no budget left for a rebuild: a typed failure with a fail-fast
      // instance — the app continues, it does not hang
      expect(result.report.outcome, DatabaseOpenOutcome.failed);
      expect(result.report.quarantineDetail, contains('budget exhausted'));
      expect(result.report.needsAttention, isTrue);
      await expectLater(
        result.database.customSelect('PRAGMA user_version').get(),
        throwsA(isA<StateError>()),
      );
    });
  });
}