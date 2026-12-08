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

import 'generated/schema_v20.dart' as v20;

// Card t_44959eab (read paths): the 20→21 step makes the aggregates
// self-sufficient for the read paths — the album rollup gains the model
// fields the Dart regrouping used to compute per call (oldest scannedAt,
// summed per-track rounded duration, top genre, star date, artist sort
// key) plus the per-artist album index, and the artist rollup gains the
// star date. This test proves the step on a *real* schema-20 database file
// seeded with rollup rows, and pins what the step owns:
//  1. the upgrade reaches 21 through the real Database,
//  2. every seeded v20 row survives, columns and all,
//  3. the new columns exist and read NULL on the pre-existing rows (the
//     service bootstraps a rebuild on its first read after an upgrade),
//  4. the new per-artist index exists alongside the old ones.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const newAlbumColumns = <String>[
    'normalised_album_artist',
    'duration_seconds',
    'oldest_added_at',
    'top_genre',
    'starred_at',
  ];
  const newArtistColumns = <String>['starred_at'];
  const newIndexes = <String>['local_album_aggregate_artist_id'];

  /// Builds a real schema-20 file seeded with representative rows —
  /// including rollup rows, which is what makes this step interesting —
  /// and returns its path.
  Future<String> plantSchema20(String name) async {
    final dir = await Directory.systemTemp.createTemp(name);
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/crossonic_database.sqlite');

    final seed = v20.DatabaseAtV20(NativeDatabase(file));
    // Opening instantiates the full schema-20 and stamps user_version = 20.
    await seed.customStatement('SELECT 1');
    await seed.batch((batch) {
      batch.insert(
        seed.keyValue,
        const v20.KeyValueData(key: 'theme', value: 'dark'),
      );
      batch.insert(
        seed.localSongs,
        const v20.LocalSongsData(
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
      batch.insert(
        seed.favorites,
        const v20.FavoritesData(
          id: 'local:a-album',
          starred: '2024-07-01T00:00:00.000Z',
          type: 'album',
        ),
      );
      batch.insert(
        seed.localArtistAggregate,
        const v20.LocalArtistAggregateData(
          artistId: 'r-aurora',
          name: 'Aurora Trio',
          indexKey: 'A',
          albumCount: 1,
          songCount: 1,
          durationMs: 214000,
          newestAddedAt: '2024-06-01T12:00:00.000Z',
        ),
      );
      batch.insert(
        seed.localAlbumAggregate,
        const v20.LocalAlbumAggregateData(
          albumId: 'a-album',
          albumArtistId: 'r-aurora',
          name: 'Dawn Sessions',
          normalisedName: 'dawn sessions',
          albumArtistName: 'Aurora Trio',
          year: 2024,
          songCount: 1,
          durationMs: 214000,
          coverId: null,
          newestAddedAt: '2024-06-01T12:00:00.000Z',
          playCount: 0,
          starred: 1,
        ),
      );
      batch.insert(
        seed.localGenreAggregate,
        const v20.LocalGenreAggregateData(
          genre: 'Rock',
          songCount: 1,
          albumCount: 1,
        ),
      );
    });
    await seed.close();
    return file.path;
  }

  test('20→21 migrates a stored database and widens the aggregates', () async {
    final path = await plantSchema20('migration_20_to_21');
    final db = Database(NativeDatabase(File(path)));

    // The first query opens the database and runs the upgrade chain; a throw
    // here would fail the test (no uncaught exceptions). The chain runs on
    // past 21 to the current schema (22, folder provenance — card t_fbb4dc79);
    // the 20→21 artifacts below are what this step owns.
    final version = await db.customSelect('PRAGMA user_version').get();
    expect(version.first.data['user_version'], 22);

    // --- seeded v20 rows survive ------------------------------------------
    final keyValues = await db.select(db.keyValueTable).get();
    expect(keyValues.firstWhere((k) => k.key == 'theme').value, 'dark');
    final songs = await db.select(db.localSongsTable).get();
    expect(songs, hasLength(1));
    expect(songs.single.uuid, 'local-1');
    final favorites = await db.select(db.favoritesTable).get();
    expect(favorites.single.id, 'local:a-album');
    final artists = await db.select(db.localArtistAggregateTable).get();
    expect(artists.single.artistId, 'r-aurora');
    expect(artists.single.name, 'Aurora Trio');
    expect(artists.single.starredAt, isNull);
    final albums = await db.select(db.localAlbumAggregateTable).get();
    expect(albums.single.albumId, 'a-album');
    expect(albums.single.name, 'Dawn Sessions');
    expect(albums.single.starred, isTrue);
    // The new columns read NULL on the pre-existing row: the step only adds
    // storage; the service's first-read bootstrap rebuilds the values.
    expect(albums.single.normalisedAlbumArtist, isNull);
    expect(albums.single.durationSeconds, isNull);
    expect(albums.single.oldestAddedAt, isNull);
    expect(albums.single.topGenre, isNull);
    expect(albums.single.starredAt, isNull);
    final genres = await db.select(db.localGenreAggregateTable).get();
    expect(genres.single.genre, 'Rock');

    // --- the new columns and index exist -----------------------------------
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
    final albumTableInfo = await db
        .customSelect('PRAGMA table_info(local_album_aggregate)')
        .get();
    final albumColumns = albumTableInfo
        .map((row) => row.data['name'] as String)
        .toSet();
    for (final column in newAlbumColumns) {
      expect(
        albumColumns,
        contains(column),
        reason: 'local_album_aggregate.$column missing after 20→21',
      );
    }
    final artistTableInfo = await db
        .customSelect('PRAGMA table_info(local_artist_aggregate)')
        .get();
    final artistColumns = artistTableInfo
        .map((row) => row.data['name'] as String)
        .toSet();
    for (final column in newArtistColumns) {
      expect(
        artistColumns,
        contains(column),
        reason: 'local_artist_aggregate.$column missing after 20→21',
      );
    }
    for (final index in newIndexes) {
      expect(types[index], 'index', reason: '$index missing after 20→21');
    }
    // The schema-20 indexes are untouched.
    for (final index in [
      'local_artist_aggregate_sort',
      'local_album_aggregate_recent',
      'local_album_aggregate_name',
      'local_album_aggregate_artist',
      'local_album_aggregate_year',
      'local_album_aggregate_play_count',
    ]) {
      expect(types[index], 'index', reason: '$index missing after 20→21');
    }

    await db.close();
  });
}