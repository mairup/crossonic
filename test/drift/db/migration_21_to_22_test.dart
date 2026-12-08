/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'generated/schema_v21.dart' as v21;

// Card t_fbb4dc79 (import provenance): the 21→22 step lands the
// folder_provenance table — the folder→server binding that lets a later sync
// match the songs already cached in a folder instead of downloading
// everything from scratch. This test proves the step on a *real* schema-20
// database file, built with the same generated-helper tooling the 19→20 test
// uses (v21.DatabaseAtV21), and pins what the step owns:
//  1. the upgrade reaches 22 through the real Database,
//  2. every seeded v21 row survives,
//  3. the new table exists, is empty, and carries its server index,
//  4. a binding recorded after the migration survives a reopen.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  /// Builds a real schema-21 file seeded with representative rows and
  /// returns its path.
  Future<String> plantSchema21(String name) async {
    final dir = await Directory.systemTemp.createTemp(name);
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/crossonic_database.sqlite');

    final seed = v21.DatabaseAtV21(NativeDatabase(file));
    // Opening instantiates the full schema-21 and stamps user_version = 21.
    await seed.customStatement('SELECT 1');
    await seed.batch((batch) {
      batch.insert(
        seed.keyValue,
        const v21.KeyValueData(key: 'theme', value: 'dark'),
      );
      batch.insert(
        seed.localSongs,
        const v21.LocalSongsData(
          uuid: 'local-1',
          path: '/music/dawn_sessions/01_first_light.m4a',
          title: 'First Light',
          artist: 'Aurora Trio',
          artists: '["Aurora Trio"]',
          album: 'Dawn Sessions',
          albumArtist: 'Aurora Trio',
          year: 2024,
          genre: 'Rock',
          durationMs: 214000,
          hasCover: 0,
          state: 'indexed',
          lastModified: '2024-01-01T00:00:00.000Z',
          scannedAt: '2024-06-01T12:00:00.000Z',
        ),
      );
    });
    await seed.close();
    return file.path;
  }

  test('21→22 migrates a stored database and lands folder provenance',
      () async {
    final path = await plantSchema21('migration_21_to_22');
    final db = Database(NativeDatabase(File(path)));

    // The first query opens the database and runs the upgrade chain; a throw
    // here would fail the test (no uncaught exceptions).
    final version = await db.customSelect('PRAGMA user_version').get();
    expect(version.first.data['user_version'], 22);

    // --- seeded v21 rows survive ------------------------------------------
    final keyValues = await db.select(db.keyValueTable).get();
    expect(
      keyValues.firstWhere((k) => k.key == 'theme').value,
      'dark',
    );
    final songs = await db.select(db.localSongsTable).get();
    expect(songs, hasLength(1));
    expect(songs.single.uuid, 'local-1');
    expect(songs.single.title, 'First Light');
    expect(songs.single.artists.single, 'Aurora Trio');

    // --- the new table exists, is empty, and carries its index -------------
    final objects = await db
        .customSelect(
          'SELECT name, type FROM sqlite_master ORDER BY name',
        )
        .get();
    final names = objects.map((o) => o.data['name'] as String).toList();
    final types = Map.fromIterables(
      names,
      objects.map((o) => o.data['type'] as String),
    );
    expect(types['folder_provenance'], 'table', reason: 'missing after 21→22');
    expect(
      types['folder_provenance_server'],
      'index',
      reason: 'folder_provenance_server missing after 21→22',
    );
    expect(await db.select(db.folderProvenanceTable).get(), isEmpty);

    // --- the views still work after the 21→22 step -------------------------
    final albums = await db.select(db.localAlbums).get();
    expect(albums, hasLength(1));
    expect(albums.single.album, 'Dawn Sessions');

    await db.close();
  });

  test('a binding recorded after the migration survives a reopen', () async {
    // The step is plain CREATE TABLE — no seeding — so a database that
    // already carries the table must reopen untouched: drift stamps
    // user_version, the chain does not re-run, and rows written through the
    // repository stay readable.
    final path = await plantSchema21('migration_21_to_22_reopen');
    final first = Database(NativeDatabase(File(path)));
    await first.customSelect('PRAGMA user_version').get();
    await FolderProvenanceRepository(database: first)
        .record('/music/synced/', 'srv-1');
    await first.close();

    final second = Database(NativeDatabase(File(path)));
    final version = await second.customSelect('PRAGMA user_version').get();
    expect(version.first.data['user_version'], 22);
    final repo = FolderProvenanceRepository(database: second);
    expect(await repo.serverForFolder('/music/synced'), 'srv-1');
    final rows = await second.select(second.folderProvenanceTable).get();
    expect(rows, hasLength(1));
    // the trailing slash was normalized away at record time
    expect(rows.single.folder, '/music/synced');
    expect(rows.single.matchedSongs, 0);
    await second.close();
  });
}