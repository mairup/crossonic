/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/database/db_open_failure.dart';
import 'package:crossonic/data/services/database/migration_error.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

// Card t_202b4b0d: the 13→20 upgrade has to be proven against a *real*
// schema-13 database file — the version the stable (build-36-era) release
// ships — not just against drift's in-memory schema snapshots. The fixture
// (test/drift/db/fixtures/schema13_seed.sqlite, regenerable with
// `dart run test/drift/db/fixtures/generate_schema13_fixture.dart`) carries
// representative rows: 2 artists / 2 albums / 5 tracks, 2 playlists with 5
// links, a queue, favorites, a scrobble, a download and cover-cache entries.
//
// These tests pin four things the parent card (t_1b9aa6c2) handed off:
//  1. the fixture really is v13 state (no v14+ tables or views),
//  2. the upgrade chain runs end to end on it and every seeded row survives,
//     readable through the v20 typed API (which also proves the fixture's
//     converter wire format — JSON artists/genres, Date strings — matches
//     what production wrote),
//  3. a future-version database fails typed and the open-path classifier
//     (card t_e197b465's API, used here as-is, not re-implemented) calls it
//     unknownSchema — unrecoverable, rebuild rather than retry,
//  4. a mid-chain failure rolls the per-step `user_version` writes back with
//     the rest of the transaction, so the file stays atomic (clean full
//     retry, no diverged version/schema pairing).
//
// "No uncaught exceptions" is asserted implicitly throughout: every open and
// query runs inside the test body, so any throw fails the test.
const _fixturePath = 'test/drift/db/fixtures/schema13_seed.sqlite';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<File> copyFixture(String name) async {
    final dir = await Directory.systemTemp.createTemp(name);
    addTearDown(() => dir.delete(recursive: true));
    final copy = File('${dir.path}/crossonic_database.sqlite');
    await File(_fixturePath).copy(copy.path);
    return copy;
  }

  test('the committed fixture is a real schema-13 database', () async {
    final file = await copyFixture('fixture_sanity');
    final db = Database(NativeDatabase(file, enableMigrations: false));

    final version = await db.customSelect('PRAGMA user_version').get();
    expect(version.first.data['user_version'], 13);

    final integrity = await db.customSelect('PRAGMA integrity_check').get();
    expect(integrity.first.data['integrity_check'], 'ok');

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

    // The v13 table set, complete.
    expect(
      names,
      containsAll(<String>[
        'key_value',
        'song',
        'cover_cache',
        'playlist',
        'playlist_song',
        'queue',
        'queue_song',
        'favorites',
        'scrobble',
        'song_download',
        'download_task',
        'log_message',
        'priority_queue',
      ]),
    );
    // Nothing from v14+ exists yet.
    for (final table in <String>[
      'collection_download',
      'local_songs',
      'song_links',
      'sync_album_covers',
      'local_artist_aggregate',
      'local_album_aggregate',
      'local_genre_aggregate',
      'home_snapshot',
      'local_scan_state',
      'local_scan_directory',
    ]) {
      expect(names, isNot(contains(table)), reason: '$table leaked into v13');
    }
    // The local-library views do not exist yet either.
    expect(types['local_albums'], isNot('view'));
    expect(types['local_artists'], isNot('view'));

    await db.close();
  });

  test('13→20 migrates the fixture end to end with every seeded row intact',
      () async {
    final file = await copyFixture('migration_13_fixture');
    final db = Database(NativeDatabase(file));

    // The first query opens the database and runs the upgrade chain; a
    // throw here would fail the test (no uncaught exceptions).
    final version = await db.customSelect('PRAGMA user_version').get();
    expect(version.first.data['user_version'], 21);

    // --- seeded v13 rows survive, through the v20 typed API --------------
    // Typed reads also prove the converter wire format: artists/genres are
    // stored as JSON (as the v13-era app wrote them) and parse back into
    // ArtistRef/List<String>; releaseDate parses through DateConverter.
    final songs = await db.select(db.songTable).get();
    expect(songs, hasLength(5));
    final firstLight = songs.firstWhere((s) => s.id == 'song-1');
    expect(firstLight.title, 'First Light');
    expect(firstLight.displayArtist, 'Aurora Trio');
    expect(firstLight.artists.map((a) => a.name), <String>['Aurora Trio']);
    expect(firstLight.artists.single.id, 'artist-aurora');
    expect(firstLight.genres, <String>['Rock']);
    expect(firstLight.albumId, 'album-1');
    expect(firstLight.albumName, 'Dawn Sessions');
    expect(firstLight.durationMs, 214000);
    expect(firstLight.trackNr, 1);
    expect(firstLight.updated.year, 2024);
    final bonus = songs.firstWhere((s) => s.id == 'song-5');
    expect(bonus.releaseDate.toString(), '2024-03-15');
    final nightBloom = songs.firstWhere((s) => s.id == 'song-3');
    expect(nightBloom.artists.single.name, 'Kai Matrix');
    expect(nightBloom.genres, <String>['Electronic']);

    final playlists = await db.select(db.playlistTable).get();
    expect(playlists, hasLength(2));
    final roadtrip = playlists.firstWhere((p) => p.id == 'playlist-1');
    expect(roadtrip.name, 'Roadtrip');
    expect(roadtrip.songCount, 3);
    expect(roadtrip.durationMs, 656000);
    expect(roadtrip.download, isFalse);
    final focus = playlists.firstWhere((p) => p.id == 'playlist-2');
    expect(focus.comment, 'deep work');
    expect(focus.download, isTrue);

    final playlistSongs = await db.select(db.playlistSongTable).get();
    expect(playlistSongs, hasLength(5));
    expect(
      playlistSongs.map((ps) => '${ps.playlistId}:${ps.songId}'),
      containsAll(<String>[
        'playlist-1:song-1',
        'playlist-1:song-2',
        'playlist-1:song-5',
        'playlist-2:song-3',
        'playlist-2:song-4',
      ]),
    );

    final keyValues = await db.select(db.keyValueTable).get();
    // 3 seeded rows + the `local_index_generation` counter row the 19→20
    // step seeds.
    expect(keyValues, hasLength(4));
    expect(
      keyValues.firstWhere((k) => k.key == 'theme').value,
      'dark',
    );
    expect(
      keyValues
          .firstWhere((k) => k.key == 'queue_manager.current_song')
          .value,
      'song-1',
    );
    expect(
      keyValues.firstWhere((k) => k.key == 'local_index_generation').value,
      '0',
    );

    final covers = await db.select(db.coverCacheTable).get();
    expect(covers, hasLength(2));
    final cover1 = covers.firstWhere((c) => c.coverId == 'cover-1');
    expect(cover1.size, 512000);
    expect(cover1.fileSizeKB, 500);
    expect(cover1.fileFullyWritten, isTrue);
    // bytes is the one column the chain adds to an existing table (17→18):
    // pre-existing rows must come through as NULL, not garbage.
    expect(covers.every((c) => c.bytes == null), isTrue);

    final queues = await db.select(db.queueTable).get();
    expect(queues, hasLength(1));
    expect(queues.single.name, 'Main');
    expect(queues.single.currentIndex, 1);
    expect(queues.single.loop, isFalse);
    final queueSongs = await db.select(db.queueSongTable).get();
    expect(queueSongs, hasLength(2));
    expect(queueSongs.map((q) => q.songId), <String>['song-1', 'song-2']);

    final favorites = await db.select(db.favoritesTable).get();
    expect(favorites, hasLength(1));
    expect(favorites.single.id, 'song-1');
    expect(favorites.single.type, 'song');
    expect(favorites.single.starred.year, 2024);

    final scrobbles = await db.select(db.scrobbleTable).get();
    expect(scrobbles, hasLength(1));
    expect(scrobbles.single.songId, 'song-1');
    expect(scrobbles.single.listenDurationMs, 214000);
    expect(scrobbles.single.songDurationMs, 214000);

    final songDownloads = await db.select(db.songDownloadTable).get();
    expect(songDownloads, hasLength(1));
    expect(songDownloads.single.songId, 'song-3');

    // --- v14+ tables exist and are queryable ------------------------------
    expect(await db.select(db.collectionDownloadTable).get(), isEmpty);
    expect(await db.select(db.songLinksTable).get(), isEmpty);
    expect(await db.select(db.syncAlbumCoversTable).get(), isEmpty);
    expect(await db.select(db.localSongsTable).get(), isEmpty);

    // --- the v20 cached-read-layer tables exist and are empty -------------
    expect(await db.select(db.localArtistAggregateTable).get(), isEmpty);
    expect(await db.select(db.localAlbumAggregateTable).get(), isEmpty);
    expect(await db.select(db.localGenreAggregateTable).get(), isEmpty);
    expect(await db.select(db.homeSnapshotTable).get(), isEmpty);
    expect(await db.select(db.localScanStateTable).get(), isEmpty);
    expect(await db.select(db.localScanDirectoryTable).get(), isEmpty);

    // --- the views are live, not just present ------------------------------
    // Index one local track and check both aggregations see it. This also
    // exercises json_each() over local_songs.artists in local_artists.
    await db.into(db.localSongsTable).insert(
          LocalSongsTableCompanion.insert(
            uuid: 'local-1',
            path: '/music/dawn_sessions/01_first_light.m4a',
            title: const Value('First Light'),
            artist: const Value('Aurora Trio'),
            artists: const Value(<String>['Aurora Trio']),
            album: const Value('Dawn Sessions'),
            year: const Value(2024),
            hasCover: const Value(false),
            state: const Value('indexed'),
            lastModified: DateTime.parse('2024-01-01T00:00:00.000Z'),
            scannedAt: DateTime.parse('2024-06-01T12:00:00.000Z'),
          ),
        );
    final albums = await db.select(db.localAlbums).get();
    expect(albums, hasLength(1));
    expect(albums.single.album, 'Dawn Sessions');
    expect(albums.single.albumArtist, 'Aurora Trio');
    expect(albums.single.year, 2024);
    expect(albums.single.songCount, 1);
    expect(albums.single.coverSource, isNull); // has_cover = 0

    final artists = await db.select(db.localArtists).get();
    expect(artists, hasLength(1));
    expect(artists.single.artist, 'Aurora Trio');
    expect(artists.single.songCount, 1);
    expect(artists.single.albumCount, 1);

    await db.close();
  });

  test('a future-version fixture is classified unrecoverable by the open path',
      () async {
    final file = await copyFixture('migration_future_fixture');
    // Stamp the fixture to a schema version this app build does not know —
    // what a newer app version leaves behind after a downgrade. Migrations
    // are disabled on the seeding connection so only the pragma is written.
    final seed = Database(NativeDatabase(file, enableMigrations: false));
    await seed.customStatement('PRAGMA user_version = 99');
    await seed.close();

    final db = Database(NativeDatabase(file));
    Object? error;
    StackTrace? stack;
    try {
      await db.customSelect('PRAGMA user_version').get();
    } catch (e, st) {
      error = e;
      stack = st;
    }
    expect(error, isA<DatabaseMigrationError>());
    final migrationError = error! as DatabaseMigrationError;
    expect(migrationError.fromVersion, 99);
    expect(migrationError.toVersion, 21);
    expect(migrationError.isDowngrade, isTrue);
    expect(migrationError.cause, isStateError);
    await db.close();

    // Coordinate with the failure-classification API from card t_e197b465 —
    // the same call the recovery wrapper makes — and confirm the open path
    // treats this as unknownSchema: unrecoverable, rebuild rather than retry.
    final failure = classifyDatabaseOpenFailure(error, stackTrace: stack);
    expect(failure.kind, DatabaseOpenFailureKind.unknownSchema);
    expect(failure.schemaVersionOnDisk, 99);
    expect(failure.cause, same(error));
  });

  test('a mid-chain migration failure rolls the version writes back', () async {
    // Open question #4 from t_1b9aa6c2: drift writes
    // `pragma user_version = N` after every step, and the app wraps the
    // whole chain in one transaction. If a step throws halfway, do those
    // writes roll back (⇒ clean full retry) or survive (⇒ diverged
    // version/schema pairing)? Inject the divergence the 17→18 step would
    // collide with: cover_cache already has its v18 `bytes` column.
    final file = await copyFixture('migration_midchain_failure');
    final diverge = Database(NativeDatabase(file, enableMigrations: false));
    await diverge.customStatement(
      'ALTER TABLE cover_cache ADD COLUMN bytes BLOB',
    );
    await diverge.close();

    final db = Database(NativeDatabase(file));
    await expectLater(
      db.customSelect('PRAGMA user_version').get(),
      throwsA(
        isA<DatabaseMigrationError>()
            .having((e) => e.fromVersion, 'fromVersion', 13)
            .having((e) => e.toVersion, 'toVersion', 21)
            .having((e) => e.isDowngrade, 'isDowngrade', isFalse)
            .having(
              (e) => e.cause,
              'cause',
              isA<SqliteException>()
                  .having((c) => c.message, 'message', contains('duplicate column')),
            ),
      ),
    );
    await db.close();

    // The chain is atomic: steps 13→17 ran inside the transaction, then
    // 17→18 threw — the rollback reverts the DDL *and* the per-step version
    // writes together. The file is still exactly at 13, so the next open
    // retries the whole chain instead of resuming from a lie.
    final check = Database(NativeDatabase(file, enableMigrations: false));
    final version = await check.customSelect('PRAGMA user_version').get();
    expect(version.first.data['user_version'], 13);
    final partial = await check
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name = 'collection_download'",
        )
        .get();
    expect(partial, isEmpty, reason: 'step 13→14 DDL survived the rollback');
    await check.close();
  });
}