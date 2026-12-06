/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

/// A drift database migration failed.
///
/// The migration strategy (see `Database.migration`) wraps every step of the
/// upgrade chain in this error. A database that cannot be migrated — an old
/// schema the chain does not cover, a future version after an app downgrade,
/// or a step that throws inside drift (for example the uncaught
/// `Bad state: No element` seen on a stored web database) — surfaces as this
/// typed error instead of an uncaught exception reaching the app shell.
///
/// It carries the version range the upgrade was asked to run and the
/// underlying [cause], so the open path can classify the failure and decide
/// whether to retry, quarantine the stored database or rebuild it fresh
/// (Mai's policy: try to migrate old schemas, and when that is impossible,
/// rebuild — never hang, never ask the user to clear storage by hand).
class DatabaseMigrationError implements Exception {
  /// The schema version the stored database was on when the upgrade started.
  final int fromVersion;

  /// The schema version the upgrade was targeting (the app's current
  /// `schemaVersion`).
  final int toVersion;

  /// The underlying failure thrown by a migration step or by drift's
  /// migration machinery.
  final Object cause;

  /// The stack trace of [cause].
  final StackTrace causeStackTrace;

  const DatabaseMigrationError({
    required this.fromVersion,
    required this.toVersion,
    required this.cause,
    required this.causeStackTrace,
  });

  /// True when the stored database is *newer* than the app schema — the
  /// upgrade chain can only move forward, so this needs a rebuild (or an app
  /// update) rather than a migration retry.
  bool get isDowngrade => fromVersion > toVersion;

  @override
  String toString() =>
      'Database migration $fromVersion→$toVersion failed: '
      '$cause';
}