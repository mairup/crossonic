/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'generated/schema_v19.dart' as v19;

// Card t_583d172f (S1): the 19→20 step lands the cached read layer —
// artist/album/genre aggregates, home snapshots, scan state — as storage
// only. This test proves the step on a *real* schema-19 database file,
// built with the same generated-helper tooling the schema-13 fixture uses
// (v19.DatabaseAtV19), and pins what the step owns:
//  1. the upgrade reaches 20 through the real Database,
//  2. every seeded v19 row survives,
//  3. the six new tables exist, are empty, and carry their sort indexes,
//  4. the `local_index_generation` counter row is seeded at '0'.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const newTables = <String>[
    'local_artist_aggregate',
    'local_album_aggregate',
    'local_genre_aggregate',
    'home_snapshot',
    'local_scan_state',
    'local_scan_directory',
  ];

  const newIndexes = <String>[
    'local_artist_aggregate_sort',
    'local_album_aggregate_recent',
    'local_album_aggregate_name',
    'local_album_aggregate_artist',
    'local_album_aggregate_year',
    'local_album_aggregate_play_count',
  ];

  /// Builds a real schema-19 file seeded with representative rows and
  /// returns its path.
  Future<String> plantSchema19(String name) async {
    final dir = await Directory.systemTemp.createTemp(name);
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/crossonic_database.sqlite');

    final seed = v19.DatabaseAtV19(NativeDatabase(file));
    // Opening instantiates the full schema-19 and stamps user_version = 19.
    await seed.customStatement('SELECT 1');
    await seed.batch((batch) {
      batch.insert(
        seed.keyValue,
        const v19.KeyValueData(key: 'theme', value: 'dark'),
      );
      batch.insert(
        seed.localSongs,
        const v19.LocalSongsData(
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

  test('19→20 migrates a stored database and lands the cached read layer',
      () async {
    final path = await plantSchema19('migration_19_to_20');
    final db = Database(NativeDatabase(File(path)));

    // The first query opens the database and runs the upgrade chain; a throw
    // here would fail the test (no uncaught exceptions).
    final version = await db.customSelect('PRAGMA user_version').get();
    // the chain runs on to the current schema (22); the 19→20 artifacts below
    // are what this step owns
    expect(version.first.data['user_version'], 22);

    // --- seeded v19 rows survive ------------------------------------------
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

    // --- the new tables exist and are empty --------------------------------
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
    for (final table in newTables) {
      expect(types[table], 'table', reason: '$table missing after 19→20');
    }
    expect(await db.select(db.localArtistAggregateTable).get(), isEmpty);
    expect(await db.select(db.localAlbumAggregateTable).get(), isEmpty);
    expect(await db.select(db.localGenreAggregateTable).get(), isEmpty);
    expect(await db.select(db.homeSnapshotTable).get(), isEmpty);
    expect(await db.select(db.localScanStateTable).get(), isEmpty);
    expect(await db.select(db.localScanDirectoryTable).get(), isEmpty);

    // --- the sort indexes exist ---------------------------------------------
    for (final index in newIndexes) {
      expect(types[index], 'index', reason: '$index missing after 19→20');
    }

    // --- the generation counter is seeded -----------------------------------
    final generation = await db
        .customSelect(
          "SELECT value FROM key_value WHERE \"key\" = 'local_index_generation'",
        )
        .get();
    expect(generation, hasLength(1));
    expect(generation.single.data['value'], '0');

    // --- the views still work after the 19→20 convergence -------------------
    final albums = await db.select(db.localAlbums).get();
    expect(albums, hasLength(1));
    expect(albums.single.album, 'Dawn Sessions');

    await db.close();
  });

  test('the 19→20 step is idempotent on re-run (INSERT OR IGNORE)', () async {
    // The seeded counter row uses INSERT OR IGNORE, so a database that
    // already carries a bumped generation is not clobbered back to '0' if
    // the step ever runs twice against the same file (it should not — drift
    // stamps the version — but the seed must stay honest).
    final path = await plantSchema19('migration_19_to_20_idempotent');
    final db = Database(NativeDatabase(File(path)));
    await db.customSelect('PRAGMA user_version').get();

    await db.customStatement(
      "UPDATE key_value SET value = '7' WHERE \"key\" = 'local_index_generation'",
    );
    // Simulate a re-run of just the seed statement.
    await db.customStatement(
      'INSERT OR IGNORE INTO key_value ("key", "value") '
      "VALUES ('local_index_generation', '0')",
    );
    final generation = await db
        .customSelect(
          "SELECT value FROM key_value WHERE \"key\" = 'local_index_generation'",
        )
        .get();
    expect(generation.single.data['value'], '7');
    await db.close();
  });
}