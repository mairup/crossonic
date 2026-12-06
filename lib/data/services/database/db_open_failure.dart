/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:flutter/foundation.dart';

/// Why a database open attempt failed.
///
/// The classifier is deliberately message-based and platform-neutral: on
/// native, drift surfaces `SqliteException`s whose messages are stable SQLite
/// engine strings, while the web worker serializes open errors down to their
/// `toString()` — so a typed result-code check would not be portable across
/// the two engines. [DatabaseOpenFailure.cause] keeps the original exception
/// for logging either way.
enum DatabaseOpenFailureKind {
  /// Lock, busy or I/O error — another process holds the file or the disk
  /// stalled. Retrying with a fresh instance may succeed.
  transientIo,

  /// The file exists but is not a usable SQLite database: corrupt, truncated
  /// or garbage bytes.
  corruptFile,

  /// The migration ran but failed: a step threw, or the database did not end
  /// at the schema version the app expects.
  migrationFailed,

  /// The on-disk schema version is newer or unknown to this app build —
  /// drift refuses to guess a downgrade.
  unknownSchema,

  /// The open did not complete within the attempt budget: a wedged worker or
  /// isolate. The file itself may be fine.
  timedOut,

  /// Anything else. The [DatabaseOpenFailure.cause] is kept for logging.
  unclassified,
}

/// A structured description of a failed database open, for the log and for
/// the recovery path. [schemaVersionOnDisk] is best effort: it is parsed
/// from the errors drift itself reports (a refused downgrade names the
/// stored version, the open probe names the version it found) and is null
/// when the file could not be read at all.
@immutable
class DatabaseOpenFailure {
  final DatabaseOpenFailureKind kind;

  /// The schema version found on disk, when it could be detected.
  final int? schemaVersionOnDisk;

  /// The underlying exception that led to this classification.
  final Object? cause;

  final StackTrace? stackTrace;

  const DatabaseOpenFailure({
    required this.kind,
    this.schemaVersionOnDisk,
    this.cause,
    this.stackTrace,
  });

  @override
  String toString() =>
      'DatabaseOpenFailure($kind, schemaVersionOnDisk: '
      '$schemaVersionOnDisk, cause: $cause)';
}

final RegExp _downgradeVersion = RegExp(r'from versions (\d+)');
final RegExp _probeVersion = RegExp(r'at schema version (\d+)');
final RegExp _migrationFromVersion = RegExp(r'database migration (\d+)');

/// Classifies [error] from a database open attempt.
///
/// Pure and side-effect free so the recovery wrapper, the log and tests all
/// see the same typed result. Unknown errors map to
/// [DatabaseOpenFailureKind.unclassified] rather than throwing — a
/// classification failure must never become an open failure.
DatabaseOpenFailure classifyDatabaseOpenFailure(
  Object error, {
  StackTrace? stackTrace,
}) {
  if (error is TimeoutException) {
    return DatabaseOpenFailure(
      kind: DatabaseOpenFailureKind.timedOut,
      cause: error,
      stackTrace: stackTrace,
    );
  }

  final message = error.toString();
  final lower = message.toLowerCase();

  int? versionOf(RegExp pattern) {
    final match = pattern.firstMatch(message);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  // drift refuses to run migration steps backwards: the stored version is
  // newer than anything this app build knows.
  if (lower.contains('asked to downgrade')) {
    return DatabaseOpenFailure(
      kind: DatabaseOpenFailureKind.unknownSchema,
      schemaVersionOnDisk: versionOf(_downgradeVersion),
      cause: error,
      stackTrace: stackTrace,
    );
  }

  // SQLite engine strings for a file that is not (or no longer is) a usable
  // database: SQLITE_NOTADB and SQLITE_CORRUPT.
  if (lower.contains('file is not a database') ||
      lower.contains('database disk image is malformed') ||
      lower.contains('is not a database')) {
    return DatabaseOpenFailure(
      kind: DatabaseOpenFailureKind.corruptFile,
      cause: error,
      stackTrace: stackTrace,
    );
  }

  // Lock contention and I/O stalls: SQLITE_BUSY, SQLITE_LOCKED, SQLITE_IOERR
  // and SQLITE_CANTOPEN. A retry may well succeed.
  if (lower.contains('database is locked') ||
      lower.contains('database is busy') ||
      lower.contains('disk i/o error') ||
      lower.contains('unable to open database file')) {
    return DatabaseOpenFailure(
      kind: DatabaseOpenFailureKind.transientIo,
      cause: error,
      stackTrace: stackTrace,
    );
  }

  // The migration strategy wraps every failure of the upgrade chain in
  // DatabaseMigrationError, whose toString names the version range it ran
  // ('Database migration 13→19 failed: <cause>'). A chain that cannot
  // migrate never brings the stored database to the app's schema, so this
  // classifies as a migration failure and the open path quarantines and
  // rebuilds it. Matching the message (not the type) keeps the classifier
  // portable: the web worker serializes errors down to their toString(),
  // and a wrapped downgrade or IO error is caught by the more specific
  // checks above.
  if (lower.contains('database migration') && lower.contains('failed')) {
    final version = _migrationFromVersion.firstMatch(lower);
    return DatabaseOpenFailure(
      kind: DatabaseOpenFailureKind.migrationFailed,
      schemaVersionOnDisk: version == null
          ? null
          : int.tryParse(version.group(1)!),
      cause: error,
      stackTrace: stackTrace,
    );
  }

  // The open probe found the database at a version the migration did not
  // bring to what the app expects.
  if (lower.contains('at schema version')) {
    return DatabaseOpenFailure(
      kind: DatabaseOpenFailureKind.migrationFailed,
      schemaVersionOnDisk: versionOf(_probeVersion),
      cause: error,
      stackTrace: stackTrace,
    );
  }

  return DatabaseOpenFailure(
    kind: DatabaseOpenFailureKind.unclassified,
    cause: error,
    stackTrace: stackTrace,
  );
}