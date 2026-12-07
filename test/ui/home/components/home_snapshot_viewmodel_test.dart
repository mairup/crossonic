/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_codec.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/ui/home/components/artist_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/data_source.dart';
import 'package:crossonic/ui/home/components/release_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/song_list_viewmodel.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

// The home snapshot gates (card S3): a cold start paints the persisted
// section before any source is contacted, an unchanged library issues no
// writes, a moved signature invalidates and replaces, and a failing refresh
// never blanks the page.

class MockSongDataSource extends Mock
    implements HomeComponentDataSource<Song> {}

class MockAlbumDataSource extends Mock
    implements HomeComponentDataSource<Album> {}

class MockArtistDataSource extends Mock
    implements HomeComponentDataSource<Artist> {}

class MockHomeViewModel extends Mock implements HomeViewModel {}

class MockAuthRepository extends Mock implements AuthRepository {}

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

Album makeAlbum(String id) => Album(
  id: id,
  name: 'Album $id',
  coverId: 'c-$id',
  songs: null,
  songCount: 3,
  displayArtist: 'Artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  releaseDate: null,
  originalDate: null,
  version: null,
  musicBrainzId: null,
);

Artist makeArtist(String id) => Artist(
  id: id,
  name: 'Artist $id',
  coverId: 'c-$id',
  albums: null,
  albumCount: 2,
  genres: const [],
);

void main() {
  late Database database;
  late KeyValueRepository keyValue;
  late HomeSnapshotStore store;
  late MockHomeViewModel homeViewModel;

  setUp(() {
    database = Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    final auth = MockAuthRepository();
    when(() => auth.servers).thenReturn([]);
    when(() => auth.isServerAuthenticated(any())).thenReturn(false);
    store = HomeSnapshotStore(
      database: database,
      keyValue: keyValue,
      auth: auth,
    );
    homeViewModel = MockHomeViewModel();
    when(() => homeViewModel.seed).thenReturn(null);
    when(() => homeViewModel.initialLoad).thenAnswer((_) async {});
  });

  tearDown(() async {
    await database.close();
  });

  /// Seeds a snapshot row with a sentinel timestamp, so a later rewrite is
  /// provable by the timestamp moving.
  Future<void> seedRow(
    String sectionKey,
    String signature,
    String payload,
  ) async {
    await database
        .into(database.homeSnapshotTable)
        .insertOnConflictUpdate(
          HomeSnapshotTableCompanion.insert(
            sectionKey: sectionKey,
            sourceSignature: signature,
            payload: payload,
            computedAt: 12345,
          ),
        );
  }

  /// Pumps the event loop until [condition] holds (the snapshot paint and
  /// the database reads are async).
  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 200 && !condition(); i++) {
      await Future.delayed(Duration.zero);
    }
  }

  HomeSectionSnapshot<Song> songSnapshot({
    String sectionKey = 'songs:favorite:10',
    bool seedSensitive = false,
  }) => HomeSectionSnapshot<Song>(
    sectionKey: sectionKey,
    store: store,
    pageSize: 10,
    encode: encodeSongSnapshot,
    decode: decodeSongSnapshot,
    seedSensitive: seedSensitive,
  );

  group('gate (a): cold start paints the snapshot first', () {
    test(
      'content is on screen before any data source future completes, '
      'and the refresh replaces it',
      () async {
        final dataSource = MockSongDataSource();
        await seedRow(
          'songs:favorite:10',
          'gen:0',
          encodeSongSnapshot(null, [makeSong('s1'), makeSong('s2')]),
        );
        // the merged read is held open: nothing settles until the test says so
        final gate = Completer<Result<Iterable<Song>>>();
        when(
          () => dataSource.get(any(), seed: any(named: 'seed')),
        ).thenAnswer((_) => gate.future);

        final vm = HomeSongListViewModel(
          dataSource: dataSource,
          homeViewModel: homeViewModel,
          snapshot: songSnapshot(),
        );
        await waitFor(() => vm.status == FetchStatus.success);

        // the first frame is complete: the snapshot content, no spinner
        expect(vm.songs.map((s) => s.id), ['s1', 's2']);
        expect(vm.status, FetchStatus.success);
        expect(vm.snapshotStale, isFalse);
        // the background refresh started but has not settled
        verify(
          () => dataSource.get(10, seed: any(named: 'seed')),
        ).called(1);

        gate.complete(Result.ok([makeSong('fresh')]));
        await vm.load();
        await waitFor(() => vm.songs.single.id == 'fresh');

        expect(vm.songs.single.id, 'fresh');
        expect(vm.snapshotStale, isFalse);
        vm.dispose();
      },
    );

    test('a section without a stored snapshot loads as before', () async {
      final dataSource = MockSongDataSource();
      when(
        () => dataSource.get(any(), seed: any(named: 'seed')),
      ).thenAnswer((_) async => Result.ok([makeSong('live')]));

      final vm = HomeSongListViewModel(
        dataSource: dataSource,
        homeViewModel: homeViewModel,
        snapshot: songSnapshot(),
      );
      await vm.load();

      expect(vm.status, FetchStatus.success);
      expect(vm.songs.single.id, 'live');
      vm.dispose();
    });
  });

  group('gate (b): an unchanged library issues no writes', () {
    test('paints from the snapshot and leaves the row untouched', () async {
      final dataSource = MockSongDataSource();
      final items = [makeSong('s1')];
      await seedRow(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, items),
      );
      // the load returns exactly what is stored: same signature, same payload
      when(
        () => dataSource.get(any(), seed: any(named: 'seed')),
      ).thenAnswer((_) async => Result.ok(items));

      final vm = HomeSongListViewModel(
        dataSource: dataSource,
        homeViewModel: homeViewModel,
        snapshot: songSnapshot(),
      );
      await vm.load();

      expect(vm.status, FetchStatus.success);
      expect(vm.songs.map((s) => s.id), ['s1']);
      // the sentinel timestamp never moved: saveIfChanged skipped the write
      final row = await store.read('songs:favorite:10');
      expect(row!.computedAt, 12345);
      vm.dispose();
    });
  });

  group('gate (c): a changed index generation invalidates and replaces', () {
    test(
      'the stale snapshot paints in the updating state, then the refresh '
      'replaces it and rewrites the row',
      () async {
        final dataSource = MockSongDataSource();
        await seedRow(
          'songs:favorite:10',
          'gen:0',
          encodeSongSnapshot(null, [makeSong('old')]),
        );
        // the local index moved on since the snapshot was computed
        await keyValue.store(HomeSnapshotStore.indexGenerationKey, 1);
        final gate = Completer<Result<Iterable<Song>>>();
        when(
          () => dataSource.get(any(), seed: any(named: 'seed')),
        ).thenAnswer((_) => gate.future);

        final vm = HomeSongListViewModel(
          dataSource: dataSource,
          homeViewModel: homeViewModel,
          snapshot: songSnapshot(),
        );
        await waitFor(() => vm.status == FetchStatus.success);

        // the stale snapshot paints, but never as final: updating state on
        expect(vm.songs.single.id, 'old');
        expect(vm.snapshotStale, isTrue);
        expect(vm.status, FetchStatus.success);

        gate.complete(Result.ok([makeSong('new')]));
        await vm.load();
        await waitFor(() => vm.songs.single.id == 'new');

        // the refresh settled: the new content replaced the stale one and
        // the row was rewritten under the current signature
        expect(vm.songs.single.id, 'new');
        expect(vm.snapshotStale, isFalse);
        final row = await store.read('songs:favorite:10');
        expect(row!.sourceSignature, contains('gen:1'));
        expect(row.computedAt, isNot(12345));
        vm.dispose();
      },
    );
  });

  group('gate (d): an unreachable server still paints the snapshot', () {
    test('a failing refresh never blanks the painted content', () async {
      final dataSource = MockSongDataSource();
      await seedRow(
        'songs:favorite:10',
        'gen:0',
        encodeSongSnapshot(null, [makeSong('s1')]),
      );
      // every source failed: the merged read reports the failure
      when(
        () => dataSource.get(any(), seed: any(named: 'seed')),
      ).thenAnswer((_) async => Result.error(Exception('all sources failed')));

      final vm = HomeSongListViewModel(
        dataSource: dataSource,
        homeViewModel: homeViewModel,
        snapshot: songSnapshot(),
      );
      await vm.load();

      expect(vm.status, FetchStatus.success);
      expect(vm.songs.map((s) => s.id), ['s1']);
      vm.dispose();
    });

    test(
      'stale snapshot content survives a failed refresh, still marked '
      'as updating — never shown as final',
      () async {
        final dataSource = MockSongDataSource();
        await seedRow(
          'songs:favorite:10',
          'gen:0',
          encodeSongSnapshot(null, [makeSong('old')]),
        );
        await keyValue.store(HomeSnapshotStore.indexGenerationKey, 1);
        when(
          () => dataSource.get(any(), seed: any(named: 'seed')),
        ).thenAnswer((_) async => Result.error(Exception('unreachable')));

        final vm = HomeSongListViewModel(
          dataSource: dataSource,
          homeViewModel: homeViewModel,
          snapshot: songSnapshot(),
        );
        await vm.load();

        expect(vm.songs.single.id, 'old');
        expect(vm.status, FetchStatus.success);
        expect(vm.snapshotStale, isTrue);
        vm.dispose();
      },
    );

    test('without a snapshot, a failing load still reports failure',
        () async {
      final dataSource = MockSongDataSource();
      when(
        () => dataSource.get(any(), seed: any(named: 'seed')),
      ).thenAnswer((_) async => Result.error(Exception('all sources failed')));

      final vm = HomeSongListViewModel(
        dataSource: dataSource,
        homeViewModel: homeViewModel,
        snapshot: songSnapshot(),
      );
      await vm.load();

      expect(vm.status, FetchStatus.failure);
      expect(vm.songs, isEmpty);
      vm.dispose();
    });
  });

  group('seed-driven sections', () {
    test(
      'a new launch seed paints the stored draw as updating, then replaces',
      () async {
        final dataSource = MockSongDataSource();
        when(() => homeViewModel.seed).thenReturn('new-seed');
        await seedRow(
          'songs:random:10',
          'gen:0',
          encodeSongSnapshot('old-seed', [makeSong('old')]),
        );
        final gate = Completer<Result<Iterable<Song>>>();
        when(
          () => dataSource.get(any(), seed: any(named: 'seed')),
        ).thenAnswer((_) => gate.future);

        final vm = HomeSongListViewModel(
          dataSource: dataSource,
          homeViewModel: homeViewModel,
          snapshot: songSnapshot(
            sectionKey: 'songs:random:10',
            seedSensitive: true,
          ),
        );
        await waitFor(() => vm.status == FetchStatus.success);

        expect(vm.songs.single.id, 'old');
        expect(vm.snapshotStale, isTrue);

        gate.complete(Result.ok([makeSong('new')]));
        await vm.load();
        await waitFor(() => vm.songs.single.id == 'new');

        expect(vm.songs.single.id, 'new');
        expect(vm.snapshotStale, isFalse);
        // the row kept ONE key and now carries the new seed
        final row = await store.read('songs:random:10');
        expect(decodeSongSnapshot(row!.payload)!.seed, 'new-seed');
        vm.dispose();
      },
    );
  });

  group('the other section kinds wire the same way', () {
    test('the release section paints and persists through the album codec',
        () async {
      final dataSource = MockAlbumDataSource();
      await seedRow(
        'releases:recentlyAdded:20',
        'gen:0',
        encodeAlbumSnapshot(null, [makeAlbum('a1')]),
      );
      final gate = Completer<Result<Iterable<Album>>>();
      when(
        () => dataSource.get(any(), seed: any(named: 'seed')),
      ).thenAnswer((_) => gate.future);

      final vm = HomeReleaseListViewModel(
        dataSource: dataSource,
        homeViewModel: homeViewModel,
        snapshot: HomeSectionSnapshot<Album>(
          sectionKey: 'releases:recentlyAdded:20',
          store: store,
          pageSize: 20,
          encode: encodeAlbumSnapshot,
          decode: decodeAlbumSnapshot,
        ),
      );
      await waitFor(() => vm.status == FetchStatus.success);
      expect(vm.albums.single.id, 'a1');

      gate.complete(Result.ok([makeAlbum('a2')]));
      await vm.load();
      await waitFor(() => vm.albums.single.id == 'a2');
      expect(vm.albums.single.id, 'a2');
      expect(vm.snapshotStale, isFalse);
      vm.dispose();
    });

    test('the artist section paints and persists through the artist codec',
        () async {
      final dataSource = MockArtistDataSource();
      await seedRow(
        'artists:favorite:20',
        'gen:0',
        encodeArtistSnapshot(null, [makeArtist('ar1')]),
      );
      when(
        () => dataSource.get(any(), seed: any(named: 'seed')),
      ).thenAnswer((_) async => Result.ok([makeArtist('ar1')]));

      final vm = HomeArtistListViewModel(
        dataSource: dataSource,
        homeViewModel: homeViewModel,
        snapshot: HomeSectionSnapshot<Artist>(
          sectionKey: 'artists:favorite:20',
          store: store,
          pageSize: 20,
          encode: encodeArtistSnapshot,
          decode: decodeArtistSnapshot,
        ),
      );
      await vm.load();

      expect(vm.status, FetchStatus.success);
      expect(vm.artists.single.id, 'ar1');
      // unchanged library: the sentinel timestamp never moved
      final row = await store.read('artists:favorite:20');
      expect(row!.computedAt, 12345);
      vm.dispose();
    });
  });
}