/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// The per-server cache demotion at the database level: [Database.clearServerData]
/// drops a removed server's cache attribution along with its scoped rows, and
/// [Database.demoteServerCache] drops only the attribution. In both cases the
/// `local_songs` rows — and with them the files they name — survive, so a
/// cached song becomes a custom user file instead of a ghost server item.
void main() {
  late db.Database database;
  late SongLinkRepository links;
  late FolderProvenanceRepository provenance;

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    links = SongLinkRepository(database: database);
    provenance = FolderProvenanceRepository(database: database);
  });

  tearDown(() async {
    await database.close();
  });

  Future<void> seedLocalRow({
    required String uuid,
    required String path,
    String? serverSongId,
  }) => database.managers.localSongsTable.create(
    (o) => o(
      uuid: uuid,
      path: path,
      serverSongId: serverSongId == null ? const Value(null) : Value(serverSongId),
      lastModified: DateTime.now(),
      scannedAt: DateTime.now(),
    ),
  );

  Future<void> seedServerSong(String id) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: '',
      title: 'Track',
      displayArtist: 'Artist',
      updated: DateTime.now(),
    ),
  );

  Future<void> seedFavorite(String id) =>
      database.managers.favoritesTable.create(
        (o) => o(id: id, starred: DateTime.now(), type: 'song'),
      );

  /// One server's worth of cache: a mapped row, its link, a stored server
  /// song, a favorite and a folder binding — plus a second server's equivalents
  /// and one unlinked user file, none of which may be touched.
  Future<void> seedTwoServerCache() async {
    await seedServerSong('srvA:raw1');
    await seedServerSong('srvB:raw1');
    await seedFavorite('srvA:raw1');
    await seedFavorite('srvB:raw1');
    await seedLocalRow(uuid: 'u1', path: 'A/Album/01 - One.mp3', serverSongId: 'srvA:raw1');
    await seedLocalRow(uuid: 'u2', path: 'B/Album/01 - One.mp3', serverSongId: 'srvB:raw1');
    await seedLocalRow(uuid: 'u3', path: 'user/keep.mp3');
    await links.linkExact(localUuid: 'u1', serverConfigId: 'srvA', serverSongId: 'raw1');
    await links.linkExact(localUuid: 'u2', serverConfigId: 'srvB', serverSongId: 'raw1');
    await provenance.record('/folderA', 'srvA');
    await provenance.record('/folderB', 'srvB');
  }

  Future<db.LocalSongsTableData?> rowByUuid(String uuid) =>
      (database.select(
        database.localSongsTable,
      )..where((t) => t.uuid.equals(uuid))).getSingleOrNull();

  Future<List<db.SongLinksTableData>> allLinks() =>
      database.select(database.songLinksTable).get();

  Future<List<db.FolderProvenanceTableData>> allProvenance() =>
      database.select(database.folderProvenanceTable).get();

  test('clearServerData demotes the server cache and keeps the files', () async {
    await seedTwoServerCache();

    await database.clearServerData('srvA');

    // the rows and files survive: u1 is now a custom user file
    expect(await rowByUuid('u1'), isNotNull);
    expect((await rowByUuid('u1'))!.serverSongId, isNull);
    // the other server's cache is untouched
    expect((await rowByUuid('u2'))!.serverSongId, 'srvB:raw1');
    expect((await rowByUuid('u3'))!.serverSongId, isNull);
    // the server attribution of srvA is gone, srvB's stays
    final remaining = await allLinks();
    expect(remaining, hasLength(1));
    expect(remaining.single.serverConfigId, 'srvB');
    final bindings = await allProvenance();
    expect(bindings, hasLength(1));
    expect(bindings.single.serverConfigId, 'srvB');
    // the scoped server data of srvA is cleared, srvB's stays
    final songs = await database.select(database.songTable).get();
    expect(songs.map((s) => s.id), ['srvB:raw1']);
    final favorites = await database.select(database.favoritesTable).get();
    expect(favorites.map((f) => f.id), ['srvB:raw1']);
  });

  test('demoteServerCache drops only the attribution, not the server data', () async {
    await seedTwoServerCache();

    await database.demoteServerCache('srvA');

    // the file row survives, unlinked
    expect(await rowByUuid('u1'), isNotNull);
    expect((await rowByUuid('u1'))!.serverSongId, isNull);
    expect((await rowByUuid('u2'))!.serverSongId, 'srvB:raw1');
    final remaining = await allLinks();
    expect(remaining, hasLength(1));
    expect(remaining.single.serverConfigId, 'srvB');
    final bindings = await allProvenance();
    expect(bindings, hasLength(1));
    expect(bindings.single.serverConfigId, 'srvB');
    // demotion is not removal: the server's cached rows stay
    final songs = await database.select(database.songTable).get();
    expect(songs.map((s) => s.id), containsAll(['srvA:raw1', 'srvB:raw1']));
    final favorites = await database.select(database.favoritesTable).get();
    expect(favorites.map((f) => f.id), containsAll(['srvA:raw1', 'srvB:raw1']));
  });

  test('clearServerData of an unknown server changes nothing', () async {
    await seedTwoServerCache();

    await database.clearServerData('srvZ');

    expect(await allLinks(), hasLength(2));
    expect((await rowByUuid('u1'))!.serverSongId, 'srvA:raw1');
    expect(await allProvenance(), hasLength(2));
  });
}