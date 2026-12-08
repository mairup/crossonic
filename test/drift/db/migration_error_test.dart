/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/database/migration_error.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'generated/schema.dart';

// Card t_1b9aa6c2: the 13→22 upgrade chain must run as one ordered chain and
// every failure of it has to surface as a typed DatabaseMigrationError — the
// dev-build boot crash was an *uncaught* "Bad state: No element" from drift's
// migration machinery leaving the app on the Loading splash forever. The
// schema-only 13→22 pair is already covered by migration_test.dart and the
// row-level fixture by migration_13_to_19_test.dart; this pins the two things
// that card owns: the chain reaches the current schema through the real
// Database, and a database the chain cannot migrate fails typed instead of uncaught.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() {
    verifier = SchemaVerifier(GeneratedHelper());
  });

  test('the 13→22 chain migrates a stored database to version 22', () async {
    final schema = await verifier.schemaAt(13);
    final db = Database(schema.newConnection());
    // The first query opens the database and runs the app's upgrade chain.
    await db.customSelect('PRAGMA user_version').get();
    final rows = await db.customSelect('PRAGMA user_version').get();
    expect(rows, isNotEmpty);
    expect(rows.first.data['user_version'], 22);
    await db.close();
  });

  test('a database newer than the app schema fails with a typed error', () async {
    final dir = await Directory.systemTemp.createTemp('migration_error_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/crossonic_database.sqlite');

    // Seed a database at a future schema version — what an app downgrade
    // leaves behind. Migrations are disabled on the seeding connection so the
    // version pragma is the only thing written; the upgrade chain only moves
    // forward, so opening this with the schema-22 Database must fail.
    final seed = Database(NativeDatabase(file, enableMigrations: false));
    await seed.customStatement('PRAGMA user_version = 99');
    await seed.close();

    final db = Database(NativeDatabase(file));
    await expectLater(
      db.customSelect('PRAGMA user_version').get(),
      throwsA(
        isA<DatabaseMigrationError>()
            .having((e) => e.fromVersion, 'fromVersion', 99)
            .having((e) => e.toVersion, 'toVersion', 22)
            .having((e) => e.isDowngrade, 'isDowngrade', isTrue)
            .having((e) => e.cause, 'cause', isStateError),
      ),
    );
    await db.close();
  });

  test('the typed error keeps the underlying cause for the open path', () {
    final cause = StateError('asked to downgrade from versions 99 to 21');
    final error = DatabaseMigrationError(
      fromVersion: 99,
      toVersion: 21,
      cause: cause,
      causeStackTrace: StackTrace.current,
    );
    expect(error.cause, same(cause));
    expect(error.toString(), contains('99→21'));
    expect(error.toString(), contains('downgrade'));
  });
}