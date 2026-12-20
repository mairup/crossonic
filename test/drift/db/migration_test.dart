// dart format width=80
// ignore_for_file: unused_local_variable, unused_import
import 'package:drift/drift.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'generated/schema.dart';

import 'generated/schema_v13.dart' as v13;
import 'generated/schema_v22.dart' as v22;
import 'generated/schema_v23.dart' as v23;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() {
    verifier = SchemaVerifier(GeneratedHelper());
  });

  group('simple database migrations', () {
    // These simple tests verify all possible schema updates with a simple (no
    // data) migration. This is a quick way to ensure that written database
    // migrations properly alter the schema.
    const versions = GeneratedHelper.versions;
    for (final (i, fromVersion) in versions.indexed) {
      group('from $fromVersion', () {
        for (final toVersion in versions.skip(i + 1)) {
          test('to $toVersion', () async {
            final schema = await verifier.schemaAt(fromVersion);
            final db = Database(schema.newConnection());
            await verifier.migrateAndValidate(db, toVersion);
            await db.close();
          });
        }
      });
    }
  });

  test('migration from prod v13 to v23 preserves user rows', () async {
    const created = '2025-01-02T03:04:05.000Z';
    const updated = '2025-02-03T04:05:06.000Z';

    await verifier.testWithDataIntegrity(
      oldVersion: 13,
      newVersion: 23,
      createOld: v13.DatabaseAtV13.new,
      createNew: v23.DatabaseAtV23.new,
      openTestedDatabase: Database.new,
      createItems: (batch, oldDb) {
        batch.insertAll(oldDb.keyValue, [
          const v13.KeyValueData(key: 'sync.quality', value: 'best'),
        ]);
        batch.insertAll(oldDb.playlist, [
          const v13.PlaylistData(
            id: 'srv1:pl1',
            name: 'Road Trip',
            comment: 'Favorites',
            created: created,
            changed: updated,
            durationMs: 180000,
            songCount: 1,
            download: 1,
            coverArt: 'srv1:cov1',
          ),
        ]);
        batch.insertAll(oldDb.song, [
          const v13.SongData(
            id: 'srv1:s1',
            coverId: 'srv1:cov1',
            title: 'Track One',
            displayArtist: 'Artist One',
            artists: '[]',
            genres: '["Rock"]',
            updated: updated,
          ),
        ]);
        batch.insertAll(oldDb.playlistSong, [
          const v13.PlaylistSongData(
            id: 1,
            playlistId: 'srv1:pl1',
            songId: 'srv1:s1',
            index: 0,
          ),
        ]);
        batch.insertAll(oldDb.favorites, [
          const v13.FavoritesData(
            id: 'srv1:s1',
            type: 'song',
            starred: created,
          ),
        ]);
        batch.insertAll(oldDb.songDownload, [
          const v13.SongDownloadData(songId: 'srv1:s1', added: created),
        ]);
      },
      validateItems: (newDb) async {
        final kv = await newDb.select(newDb.keyValue).get();
        expect(kv.map((r) => (r.key, r.value)), [('sync.quality', 'best')]);

        final playlists = await newDb.select(newDb.playlist).get();
        expect(playlists.single.id, 'srv1:pl1');
        expect(playlists.single.name, 'Road Trip');
        expect(playlists.single.download, 1);

        final songs = await newDb.select(newDb.song).get();
        expect(songs.single.id, 'srv1:s1');
        expect(songs.single.title, 'Track One');

        final plSongs = await newDb.select(newDb.playlistSong).get();
        expect(plSongs.single.playlistId, 'srv1:pl1');
        expect(plSongs.single.songId, 'srv1:s1');

        final favs = await newDb.select(newDb.favorites).get();
        expect(favs.single.id, 'srv1:s1');

        final downloads = await newDb.select(newDb.songDownload).get();
        expect(downloads.single.songId, 'srv1:s1');
      },
    );
  });

  test(
    'migration from beta v22 to v23 drops obsolete tables and keeps active rows',
    () async {
      const now = '2026-01-01T00:00:00.000Z';

      await verifier.testWithDataIntegrity(
        oldVersion: 22,
        newVersion: 23,
        createOld: v22.DatabaseAtV22.new,
        createNew: v23.DatabaseAtV23.new,
        openTestedDatabase: Database.new,
        createItems: (batch, oldDb) {
          batch.insertAll(oldDb.localSongs, [
            const v22.LocalSongsData(
              uuid: 'local-u1',
              path: 'Artist/Album/01.mp3',
              title: 'Local Track',
              artists: '["Artist"]',
              state: 'indexed',
              hasCover: 0,
              lastModified: now,
              scannedAt: now,
            ),
          ]);
          batch.insertAll(oldDb.collectionDownload, [
            const v22.CollectionDownloadData(
              type: 'album',
              id: 'srv1:al1',
              added: now,
            ),
          ]);
          batch.insertAll(oldDb.songLinks, [
            const v22.SongLinksData(
              localUuid: 'local-u1',
              serverSongId: 'srv1:s1',
              serverConfigId: 'srv1',
              linkedAt: now,
            ),
          ]);
        },
        validateItems: (newDb) async {
          final locals = await newDb.select(newDb.localSongs).get();
          expect(locals.single.uuid, 'local-u1');
          expect(locals.single.title, 'Local Track');

          final collections = await newDb
              .select(newDb.collectionDownload)
              .get();
          expect(collections.single.id, 'srv1:al1');

          final links = await newDb.select(newDb.songLinks).get();
          expect(links.single.localUuid, 'local-u1');
          expect(links.single.serverSongId, 'srv1:s1');
        },
      );
    },
  );
}
