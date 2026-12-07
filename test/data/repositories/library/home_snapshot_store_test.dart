/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_codec.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

// The snapshot store (card S3): the signature that decides freshness, the
// write-once-if-changed persistence, and the per-section facade the home
// view models drive.

class MockAuthRepository extends Mock implements AuthRepository {}

ServerConfig server(String id) => ServerConfig(
  id: id,
  label: id,
  uri: Uri.parse("https://$id.example"),
);

final localServer = ServerConfig(
  id: AuthRepository.localServerId,
  label: "Local library",
  uri: Uri.parse("local://"),
  isLocal: true,
);

Song makeSong(String id) => Song(
  id: id,
  coverId: 'c-$id',
  title: 'Title $id',
  displayArtist: 'Artist',
  artists: const [],
  album: null,
  genres: const [],
  duration: null,
  bpm: null,
  trackNr: null,
  discNr: null,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
);

void main() {
  late Database database;
  late MockAuthRepository auth;
  late HomeSnapshotStore store;

  setUp(() {
    database = Database(NativeDatabase.memory());
    auth = MockAuthRepository();
    when(() => auth.servers).thenReturn([]);
    when(() => auth.isServerAuthenticated(any())).thenReturn(false);
    store = HomeSnapshotStore(
      database: database,
      keyValue: KeyValueRepository(database: database),
      auth: auth,
    );
  });

  tearDown(() async {
    await database.close();
  });

  group('source signature', () {
    test('is the local index generation when no server is registered',
        () async {
      expect(await store.currentSignature(), 'gen:0');
    });

    test('follows the local index generation', () async {
      await KeyValueRepository(database: database)
          .store(HomeSnapshotStore.indexGenerationKey, 3);

      expect(await store.currentSignature(), 'gen:3');
    });

    test('carries every authenticated server stamp, in registry order',
        () async {
      when(() => auth.servers)
          .thenReturn([localServer, server('srv1'), server('srv2')]);
      when(() => auth.isServerAuthenticated('srv1')).thenReturn(true);
      when(() => auth.isServerAuthenticated('srv2')).thenReturn(true);

      // no stamps yet: each server contributes its id with a null stamp
      expect(
        await store.currentSignature(),
        'gen:0|srv:srv1:-|srv:srv2:-',
      );

      await store.noteRescanPass();
      final signature = await store.currentSignature();
      expect(signature, startsWith('gen:0|srv:srv1:'));
      expect(signature, contains('|srv:srv2:'));
      // the stamps are epoch milliseconds, and they differ from "no stamp"
      final stamp1 = signature.split('|')[1].split(':').last;
      final stamp2 = signature.split('|')[2].split(':').last;
      expect(int.tryParse(stamp1), isNotNull);
      expect(int.tryParse(stamp2), isNotNull);
    });

    test('excludes the local source and unauthenticated servers', () async {
      when(() => auth.servers)
          .thenReturn([localServer, server('srv1'), server('srv2')]);
      when(() => auth.isServerAuthenticated('srv1')).thenReturn(true);
      when(() => auth.isServerAuthenticated('srv2')).thenReturn(false);

      expect(await store.currentSignature(), 'gen:0|srv:srv1:-');
    });

    test('a rescan pass invalidates the signature it stamps', () async {
      when(() => auth.servers).thenReturn([server('srv1')]);
      when(() => auth.isServerAuthenticated('srv1')).thenReturn(true);
      final before = await store.currentSignature();

      await store.noteRescanPass();

      expect(await store.currentSignature(), isNot(before));
    });
  });

  group('read / saveIfChanged', () {
    test('read returns null for a section that never snapshotted', () async {
      expect(await store.read('songs:favorite:10'), isNull);
    });

    test('the first write lands and reads back', () async {
      final written = await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );
      expect(written, isTrue);

      final row = await store.read('songs:favorite:10');
      expect(row, isNotNull);
      expect(row!.sourceSignature, 'gen:0');
      expect(decodeSongSnapshot(row.payload)!.items.single.id, 's1');
    });

    test('an identical signature and payload issue no write', () async {
      await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );
      final first = await store.read('songs:favorite:10');

      // a sentinel timestamp proves the row was never rewritten
      await (database.update(database.homeSnapshotTable)
            ..where((t) => t.sectionKey.equals('songs:favorite:10')))
          .write(const HomeSnapshotTableCompanion(computedAt: Value(12345)));

      final written = await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );
      expect(written, isFalse);

      final second = await store.read('songs:favorite:10');
      expect(second!.computedAt, 12345);
      expect(second.payload, first!.payload);
    });

    test('a changed payload rewrites the row', () async {
      await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );

      final written = await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1'), makeSong('s2')]),
      );
      expect(written, isTrue);

      final row = await store.read('songs:favorite:10');
      expect(decodeSongSnapshot(row!.payload)!.items.length, 2);
    });

    test('a changed signature rewrites the row', () async {
      await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );

      final written = await store.saveIfChanged(
        'songs:favorite:10',
        'gen:1',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );
      expect(written, isTrue);

      final row = await store.read('songs:favorite:10');
      expect(row!.sourceSignature, 'gen:1');
    });
  });

  group('section facade', () {
    HomeSectionSnapshot<Song> facade({
      String sectionKey = 'songs:favorite:10',
      int pageSize = 10,
      bool seedSensitive = false,
    }) => HomeSectionSnapshot<Song>(
      sectionKey: sectionKey,
      store: store,
      pageSize: pageSize,
      encode: encodeSongSnapshot,
      decode: decodeSongSnapshot,
      seedSensitive: seedSensitive,
    );

    test('load returns null when nothing is stored', () async {
      expect(await facade().load(), isNull);
    });

    test('load paints a stored snapshot as fresh when the signature matches',
        () async {
      await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );

      final hit = await facade().load();

      expect(hit, isNotNull);
      expect(hit!.fresh, isTrue);
      expect(hit.items.single.id, 's1');
    });

    test('load paints a stored snapshot as stale when the signature moved',
        () async {
      await store.saveIfChanged(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );
      await KeyValueRepository(database: database)
          .store(HomeSnapshotStore.indexGenerationKey, 1);

      final hit = await facade().load();

      expect(hit, isNotNull);
      expect(hit!.fresh, isFalse);
      expect(hit.items.single.id, 's1');
    });

    test('load reads an undecodable payload as nothing to paint', () async {
      await database
          .into(database.homeSnapshotTable)
          .insert(
            HomeSnapshotTableCompanion.insert(
              sectionKey: 'songs:favorite:10',
              sourceSignature: 'gen:0',
              payload: 'broken',
              computedAt: 1,
            ),
            mode: InsertMode.replace,
          );

      expect(await facade().load(), isNull);
    });

    test('a seed-driven section is stale when the seed moved', () async {
      final section = facade(
        sectionKey: 'songs:random:10',
        seedSensitive: true,
      );
      await store.saveIfChanged(
        'songs:random:10',
        'gen:0',
        encodeSongSnapshot('old-seed', [makeSong('s1')]),
      );

      expect((await section.load(seed: 'old-seed'))!.fresh, isTrue);
      expect((await section.load(seed: 'new-seed'))!.fresh, isFalse);
    });

    test('save trims the items to the page size', () async {
      final section = facade(pageSize: 2);

      await section.save(items: [
        makeSong('s1'),
        makeSong('s2'),
        makeSong('s3'),
        makeSong('s4'),
      ]);

      final row = await store.read('songs:favorite:10');
      expect(decodeSongSnapshot(row!.payload)!.items.length, 2);
      expect(decodeSongSnapshot(row.payload)!.items[0].id, 's1');
    });

    test('save records the seed only for seed-driven sections', () async {
      await facade().save(seed: 'ignored', items: [makeSong('s1')]);
      final row = await store.read('songs:favorite:10');
      expect(decodeSongSnapshot(row!.payload)!.seed, isNull);

      await facade(
        sectionKey: 'songs:random:10',
        seedSensitive: true,
      ).save(seed: 'kept', items: [makeSong('s2')]);
      final randomRow = await store.read('songs:random:10');
      expect(decodeSongSnapshot(randomRow!.payload)!.seed, 'kept');
    });
  });
}