/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/database/db_open_failure.dart';
import 'package:crossonic/data/services/database/db_quarantine.dart';
import 'package:drift/drift.dart' show LazyDatabase;
import 'package:flutter/foundation.dart';

/// How a [openDatabaseWithRecovery] run ended.
enum DatabaseOpenOutcome {
  /// the stored database opened (and migrated) within the attempt budget
  opened,

  /// every attempt failed; the stored database was quarantined and a fresh
  /// one was built in its place
  rebuilt,

  /// every attempt failed and the rebuild failed too. The app still
  /// continues with the returned instance: its queries fail fast instead of
  /// hanging, and every database-backed startup stage degrades on its own.
  failed,
}

/// What happened while opening the database, for the log and the recovery
/// banner. [error]/[stackTrace] carry the last failure that led to the
/// quarantine (if any); [failure] is its typed classification (kind, detected
/// on-disk schema version, cause) for the open path and the recovery
/// decisions built on it; [quarantineDetail] describes what was moved aside
/// or removed.
@immutable
class DatabaseRecoveryReport {
  final DatabaseOpenOutcome outcome;
  final int attempts;
  final Object? error;
  final StackTrace? stackTrace;

  /// Typed classification of [error] — null when the database opened or no
  /// failure was recorded.
  final DatabaseOpenFailure? failure;
  final String? quarantineDetail;

  const DatabaseRecoveryReport({
    required this.outcome,
    required this.attempts,
    this.error,
    this.stackTrace,
    this.failure,
    this.quarantineDetail,
  });

  /// True when the user should see the recovery banner: the database was
  /// rebuilt (local data reset) or could not be recovered at all.
  bool get needsAttention => outcome != DatabaseOpenOutcome.opened;

  /// The user-facing text of the recovery banner. Deliberately free of
  /// internals: what happened and what the user may have to redo.
  String get userMessage => switch (outcome) {
    DatabaseOpenOutcome.opened => '',
    DatabaseOpenOutcome.rebuilt =>
      'Crossonic could not read the local database and rebuilt it. '
          'Local data such as playlists, downloads and cached covers may '
          'have been reset — you may need to sign in or sync again.',
    DatabaseOpenOutcome.failed =>
      'Crossonic could not read or rebuild the local database and is '
          'running without it. Please restart the app; if this keeps '
          'happening, contact support.',
  };
}

/// The opened database plus how it got opened.
@immutable
class DatabaseOpenResult {
  final Database database;
  final DatabaseRecoveryReport report;

  const DatabaseOpenResult({required this.database, required this.report});
}

/// Holds the latest [DatabaseRecoveryReport] so the app shell can show the
/// recovery banner. The report is recorded while the startup providers are
/// built, long before the banner is first drawn — no notification needed.
class DatabaseRecovery {
  DatabaseRecovery._();

  static final DatabaseRecovery instance = DatabaseRecovery._();

  DatabaseRecoveryReport? _report;

  /// The latest report, or null when the database opened without recovery
  /// (or the open has not run yet).
  DatabaseRecoveryReport? get report => _report;

  void record(DatabaseRecoveryReport report) => _report = report;

  /// Records a [DatabaseOpenOutcome.failed] report when the startup stage
  /// backstop fired and [openDatabaseWithRecovery] never completed — the
  /// app then runs on a fail-fast database instance, and this is what makes
  /// the recovery banner visible in that branch too. Never overwrites a
  /// report the open path already recorded.
  void recordStageBackstopFailure() {
    if (_report != null) return;
    record(
      const DatabaseRecoveryReport(
        outcome: DatabaseOpenOutcome.failed,
        attempts: 0,
      ),
    );
  }

  @visibleForTesting
  void resetForTesting() => _report = null;
}

/// Opens the app database with a bounded retry budget, then quarantines the
/// stored database and rebuilds it fresh if every attempt failed.
///
/// A database that cannot be opened poisons its drift instance for good —
/// the open and migration errors are cached per instance — so every attempt
/// gets a fresh [createDatabase] instance. The FIRST attempt carries the
/// migration headroom ([firstAttemptTimeout], deliberately beyond the
/// first-frame watchdog): an update's migration on a large database can
/// legitimately run past the watchdog, and abandoning it mid-transaction
/// would retry against the abandoned instance's own write lock and walk
/// towards quarantine — data loss for a database that only needed a little
/// more time. Later attempts get the standard [attemptTimeout]: an open
/// that hangs is abandoned, never waited on forever. The whole run —
/// attempts, [backoff], quarantine and rebuild — is further bounded by
/// [overallTimeout] (kept below the outer startup backstop,
/// BootReport.databaseTimeout), so startup can never wait on the database
/// longer than that budget. After [maxAttempts] failures the stored
/// database is moved aside (native: renamed for forensics; web: removed —
/// see [quarantineDriftDatabase]) and one final fresh open builds a new
/// database at the current schema.
///
/// This never throws: the worst case ([DatabaseOpenOutcome.failed]) returns
/// the degraded instance so the startup wiring continues and each
/// database-backed stage degrades on its own. The typed classification of
/// the failure travels in [DatabaseRecoveryReport.failure].
Future<DatabaseOpenResult> openDatabaseWithRecovery({
  required Database Function() createDatabase,
  Future<String?> Function(String databaseName)? quarantine,
  Duration attemptTimeout = const Duration(seconds: 10),
  Duration firstAttemptTimeout = const Duration(seconds: 30),
  Duration backoff = const Duration(milliseconds: 250),
  int maxAttempts = 3,
  Duration overallTimeout = const Duration(seconds: 55),
}) async {
  quarantine ??= quarantineDriftDatabase;

  final budget = Stopwatch()..start();
  Duration remaining() => overallTimeout - budget.elapsed;
  // The smallest budget an attempt (or the quarantine/rebuild leg) is worth
  // starting with. A window this short cannot even reach the probe, and
  // starting one leaves the outcome to a timer tick: an attempt could be
  // admitted with a fraction of a millisecond left, which makes the hard
  // overall ceiling depend on scheduler jitter instead of the budget.
  const minAttemptBudget = Duration(milliseconds: 25);

  Object? lastError;
  StackTrace? lastStackTrace;
  DatabaseOpenFailure? lastFailure;
  var attemptsMade = 0;

  for (var attempt = 1; attempt <= maxAttempts; attempt++) {
    if (remaining() < minAttemptBudget) break;
    attemptsMade = attempt;
    // The first attempt carries the migration headroom; retries get the
    // standard budget. Both are capped by what is left of the overall run.
    final attemptBudget = attempt == 1
        ? _minDuration(firstAttemptTimeout, remaining())
        : _minDuration(attemptTimeout, remaining());
    Database? database;
    try {
      database = createDatabase();
      await _probe(database).timeout(attemptBudget);
      final report = DatabaseRecoveryReport(
        outcome: DatabaseOpenOutcome.opened,
        attempts: attempt,
      );
      DatabaseRecovery.instance.record(report);
      return DatabaseOpenResult(database: database, report: report);
    } catch (e, st) {
      lastError = e;
      lastStackTrace = st;
      lastFailure = classifyDatabaseOpenFailure(e, stackTrace: st);
      Log.warn(
        'database open attempt $attempt/$maxAttempts failed '
        '(${lastFailure.kind.name})',
        e: e,
        st: st,
      );
      // Best effort: a failed open poisons the instance and closes fast.
      // A hung open cannot be closed at all (close waits for the open),
      // so it is abandoned without a close attempt — nothing waits for it.
      final instance = database;
      final closeBudget = remaining();
      if (instance != null &&
          e is! TimeoutException &&
          closeBudget > Duration.zero) {
        try {
          await instance.close()
              .timeout(_minDuration(const Duration(seconds: 2), closeBudget));
        } catch (_) {
          // abandoned on purpose
        }
      }
      // Short backoff before the next attempt, never past the overall
      // budget (linear: 250ms after attempt 1, 500ms after attempt 2, ...).
      if (attempt < maxAttempts && remaining() > Duration.zero) {
        await Future<void>.delayed(
          _minDuration(
            Duration(milliseconds: backoff.inMilliseconds * attempt),
            remaining(),
          ),
        );
      }
    }
  }

  // Every attempt failed (or the overall budget ran out): move the stored
  // database aside and build a fresh one. The quarantine itself must not be
  // able to strand the startup.
  String? quarantineDetail;
  if (remaining() >= minAttemptBudget) {
    try {
      quarantineDetail = await quarantine(
        Database.databaseName,
      ).timeout(remaining());
    } on TimeoutException catch (e, st) {
      Log.error('database quarantine timed out', e: e, st: st);
      quarantineDetail = 'quarantine timed out';
    } catch (e, st) {
      Log.error('database quarantine failed', e: e, st: st);
      quarantineDetail = 'quarantine failed: $e';
    }
  } else {
    quarantineDetail = 'quarantine skipped: open budget exhausted';
  }

  if (remaining() >= minAttemptBudget) {
    Database? fresh;
    try {
      fresh = createDatabase();
      await _probe(fresh).timeout(_minDuration(attemptTimeout, remaining()));
      final report = DatabaseRecoveryReport(
        outcome: DatabaseOpenOutcome.rebuilt,
        attempts: attemptsMade,
        error: lastError,
        stackTrace: lastStackTrace,
        failure: lastFailure,
        quarantineDetail: quarantineDetail,
      );
      Log.warn(
        'database was rebuilt after $attemptsMade failed attempts'
        '${quarantineDetail == null ? '' : ' ($quarantineDetail)'}',
        // The quarantine path and the original open error travel together
        // in this one forensics entry.
        e: lastError,
        st: lastStackTrace,
      );
      DatabaseRecovery.instance.record(report);
      return DatabaseOpenResult(database: fresh, report: report);
    } catch (e, st) {
      Log.error(
        'database rebuild failed — continuing without a working database',
        e: e,
        st: st,
      );
      final report = DatabaseRecoveryReport(
        outcome: DatabaseOpenOutcome.failed,
        attempts: attemptsMade,
        error: e,
        stackTrace: st,
        failure: classifyDatabaseOpenFailure(e, stackTrace: st),
        quarantineDetail: quarantineDetail,
      );
      DatabaseRecovery.instance.record(report);
      // The contract is to always hand back an instance: a lazy one whose
      // first query fails fast keeps the startup wiring alive (every
      // database-backed stage degrades on its own) without ever hanging.
      return DatabaseOpenResult(
        database:
            fresh ??
            Database(
              LazyDatabase(
                () async => throw StateError('database unavailable'),
              ),
            ),
        report: report,
      );
    }
  }

  // No budget left for a rebuild: hand back the fail-fast instance with the
  // last classified open failure.
  Log.error(
    'database open budget exhausted — continuing without a working database',
  );
  final report = DatabaseRecoveryReport(
    outcome: DatabaseOpenOutcome.failed,
    attempts: attemptsMade,
    error: lastError,
    stackTrace: lastStackTrace,
    failure: lastFailure,
    quarantineDetail: quarantineDetail,
  );
  DatabaseRecovery.instance.record(report);
  return DatabaseOpenResult(
    database: Database(
      LazyDatabase(() async => throw StateError('database unavailable')),
    ),
    report: report,
  );
}

/// Forces the database open (and its migration) and verifies it ended at the
/// schema the app expects. [PRAGMA user_version] is the cheapest query that
/// runs the whole open path: drift reads the stored version, runs the
/// migration steps and writes the new version before the query executes.
Future<void> _probe(Database database) async {
  final rows = await database.customSelect('PRAGMA user_version').get();
  if (rows.isEmpty) {
    throw StateError('PRAGMA user_version returned no rows');
  }
  final version = rows.first.data['user_version'];
  final expected = database.schemaVersion;
  if (version != expected) {
    throw StateError(
      'database is at schema version $version, expected $expected',
    );
  }
}

/// The smaller of two durations (`dart:math`'s [min] only covers `num`).
Duration _minDuration(Duration a, Duration b) => a <= b ? a : b;