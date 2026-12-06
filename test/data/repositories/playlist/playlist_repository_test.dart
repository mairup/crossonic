/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/playlist_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/playlist_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/playlists_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_info.dart';
import 'package:crossonic/data/services/opensubsonic/models/starred2_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSubsonicService extends Mock implements SubsonicService {}

class MockCoverRepository extends Mock implements CoverRepository {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockAuthRepository extends Mock
    with ChangeNotifier
    implements AuthRepository {}

class InMemoryEncryptedStorage implements EncryptedStorage {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> delete(String key) async => _values.remove(key);

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

class FakeFavoritesRepository extends ChangeNotifier
    implements FavoritesRepository {
  @override
  bool isFavorite(FavoriteType type, String id) => false;

  @override
  Future<Result<void>> setFavorite(
    FavoriteType type,
    String id,
    bool favorite,
  ) async => const Result.ok(null);

  @override
  void update(FavoriteType type, String id, DateTime? starred) {}

  @override
  void updateAll(
    Iterable<({FavoriteType type, String id, DateTime? starred})> list,
  ) {}

  @override
  Future<void> load() async {}
}

ChildModel _child(String id, {String? coverArt}) => ChildModel.fromJson({
  'id': id,
  'title': 'Song $id',
  'isDir': false,
  'coverArt': ?coverArt,
});

PlaylistModel _playlistModel(
  String id, {
  String name = 'Playlist',
  String? coverArt,
  List<ChildModel>? entry,
}) => PlaylistModel(
  id: id,
  name: name,
  comment: null,
  owner: 'user',
  public: false,
  songCount: entry?.length ?? 1,
  duration: 60,
  created: DateTime.utc(2025, 1, 1),
  changed: DateTime.utc(2025, 1, 2),
  coverArt: coverArt,
  allowedUser: null,
  entry: entry,
);

void main() {
  setUpAll(() {
    registerFallbackValue(
      Connection(baseUri: Uri(), auth: EmptyAuth(), supportsPost: false),
    );
  });

  late db.Database database;
  late KeyValueRepository keyValue;
  late InMemoryEncryptedStorage storage;
  late MockSubsonicService subsonic;
  late MockCoverRepository coverRepo;
  late MockSongDownloader downloader;
  late SongRepository songRepo;

  ServerInfo serverInfo() => ServerInfo(
    serverVersion: '1.0.0',
    isOpenSubsonic: true,
    subsonicVersion: '1.16.1',
    type: 'navidrome',
    isCrossonic: false,
    crossonicVersion: null,
  );

  void stubServerConnect(String uri) {
    when(() => subsonic.fetchServerInfo(Uri.parse(uri)))
        .thenAnswer((_) async => Result.ok(serverInfo()));
  }

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    storage = InMemoryEncryptedStorage();
    subsonic = MockSubsonicService();
    coverRepo = MockCoverRepository();
    downloader = MockSongDownloader();
    songRepo = SongRepository(
      db: database,
      favorites: FakeFavoritesRepository(),
    );

    when(() => subsonic.ping(any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => subsonic.getOpenSubsonicExtensions(any()))
        .thenAnswer((_) async => const Result.ok(<Never>[]));
    when(() => subsonic.getStarred2(any())).thenAnswer(
      (_) async => Result.ok(Starred2Model(song: [], album: [], artist: [])),
    );
    when(() => subsonic.getPlaylists(any()))
        .thenAnswer((_) async => Result.ok(PlaylistsModel(playlist: [])));
    when(() => coverRepo.downloadCovers(any())).thenAnswer((_) async {});
    when(() => coverRepo.removeFile(any())).thenAnswer((_) async {});
    when(() => coverRepo.ensureCleanupScheduled()).thenReturn(null);
    when(() => downloader.update(any())).thenReturn(null);
    when(() => downloader.clear()).thenAnswer((_) async {});
  });

  tearDown(() async {
    await database.close();
  });

  Future<AuthRepository> createAuthWithTwoServers() async {
    stubServerConnect('https://one.example.com');
    stubServerConnect('https://two.example.com');
    final auth = AuthRepository(
      openSubsonicService: subsonic,
      keyValueRepository: keyValue,
      database: database,
      storage: storage,
    );
    await auth.loadState();
    await auth.connect(Uri.parse('https://one.example.com'));
    await auth.loginUsernamePassword('alice', 'secret');
    await auth.connect(Uri.parse('https://two.example.com'));
    await auth.loginUsernamePassword('bob', 'hunter2');
    await pumpEventQueue();
    return auth;
  }

  group('scoping', () {
    test('refresh and _loadPlaylistSongs scope songs, playlist_song, and coverArt per server', () async {
      final auth = await createAuthWithTwoServers();
      final serverA = auth.servers.where((s) => !s.isLocal).first.id;
      final serverB = auth.servers.where((s) => !s.isLocal).last.id;

      when(() => subsonic.getPlaylists(any())).thenAnswer((inv) async {
        final con = inv.positionalArguments.first as Connection;
        final name = con.serverId == serverA ? 'List A' : 'List B';
        return Result.ok(
          PlaylistsModel(
            playlist: [_playlistModel('pl1', name: name, coverArt: 'cv1')],
          ),
        );
      });
      when(() => subsonic.getPlaylist(any(), 'pl1')).thenAnswer((inv) async {
        final con = inv.positionalArguments.first as Connection;
        final songCover = con.serverId == serverA ? 'scA' : 'scB';
        return Result.ok(
          _playlistModel(
            'pl1',
            coverArt: 'cv1',
            entry: [_child('s1', coverArt: songCover)],
          ),
        );
      });

      await auth.setActiveServer(serverA);
      final repo = PlaylistRepository(
        subsonic: subsonic,
        auth: auth,
        db: database,
        coverRepository: coverRepo,
        songDownloader: downloader,
        songRepository: songRepo,
      );
      await pumpEventQueue();

      await auth.setActiveServer(serverB);
      await pumpEventQueue();

      final loadedA = (await repo.getPlaylist(scopeId(serverA, 'pl1')))
          .tryValue!;
      final loadedB = (await repo.getPlaylist(scopeId(serverB, 'pl1')))
          .tryValue!;

      expect(loadedA.playlist.coverId, scopeId(serverA, 'cv1'));
      expect(loadedB.playlist.coverId, scopeId(serverB, 'cv1'));
      expect(loadedA.tracks.single.id, scopeId(serverA, 's1'));
      expect(loadedB.tracks.single.id, scopeId(serverB, 's1'));
      expect(loadedA.tracks.single.coverId, scopeId(serverA, 'scA'));
      expect(loadedB.tracks.single.coverId, scopeId(serverB, 'scB'));

      final psRows = await database.select(database.playlistSongTable).get();
      expect(psRows.map((r) => (r.playlistId, r.songId)).toSet(), {
        (scopeId(serverA, 'pl1'), scopeId(serverA, 's1')),
        (scopeId(serverB, 'pl1'), scopeId(serverB, 's1')),
      });
      repo.dispose();
    });

    test('downloaded playlist song that is also starred deduplicates in offlineSongIds', () async {
      final auth = await createAuthWithTwoServers();
      final serverA = auth.servers.where((s) => !s.isLocal).first.id;
      await auth.setActiveServer(serverA);

      when(() => subsonic.getPlaylists(any())).thenAnswer(
        (_) async => Result.ok(
          PlaylistsModel(playlist: [_playlistModel('pl1', coverArt: 'cv1')]),
        ),
      );
      when(() => subsonic.getPlaylist(any(), 'pl1')).thenAnswer(
        (_) async => Result.ok(
          _playlistModel('pl1', coverArt: 'cv1', entry: [_child('s1')]),
        ),
      );

      final repo = PlaylistRepository(
        subsonic: subsonic,
        auth: auth,
        db: database,
        coverRepository: coverRepo,
        songDownloader: downloader,
        songRepository: songRepo,
      );
      await pumpEventQueue();

      await repo.setDownload(scopeId(serverA, 'pl1'), true);
      await database.managers.favoritesTable.create(
        (o) => o(
          id: scopeId(serverA, 's1'),
          type: FavoriteType.song.name,
          starred: DateTime.now(),
        ),
      );

      final realDownloader = SongDownloader(
        db: database,
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: MockSubsonicRepository(),
        keyValue: keyValue,
        favorites: FakeFavoritesRepository(),
        enqueue: (_) async => true,
      );
      await keyValue.store(SongDownloader.favoritesDownloadKey, true);
      when(() => subsonic.getStarred2(any())).thenAnswer(
        (_) async => Result.ok(Starred2Model(song: [], album: [], artist: [])),
      );

      await database.managers.songTable
          .filter((f) => f.id(scopeId(serverA, 's1')))
          .getSingle();

      final ids = await realDownloader.offlineSongIds();
      // Both playlist_song and favorites use serverA:s1, so the Set holds one id
      expect(ids, {scopeId(serverA, 's1')});
      repo.dispose();
      realDownloader.dispose();
    });
  });

  group('write target', () {
    // the merged-home write rule: a write that needs a single target goes to
    // the source of the selected item, else the first authenticated real
    // server, else local — the active server is never the decider
    Future<PlaylistRepository> buildRepo(AuthRepository auth) async {
      final repo = PlaylistRepository(
        subsonic: subsonic,
        auth: auth,
        db: database,
        coverRepository: coverRepo,
        songDownloader: downloader,
        songRepository: songRepo,
      );
      await pumpEventQueue();
      return repo;
    }

    test('create resolves to the first authenticated real server, not the active one', () async {
      final auth = await createAuthWithTwoServers();
      final serverA = auth.servers.where((s) => !s.isLocal).first.id;
      final serverB = auth.servers.where((s) => !s.isLocal).last.id;
      // connecting made serverB active; the write target must still be the
      // first authenticated real server (serverA)
      await auth.setActiveServer(serverB);
      await pumpEventQueue();

      String? capturedServerId;
      when(
        () => subsonic.createPlaylist(
          any(),
          playlistName: any(named: 'playlistName'),
        ),
      ).thenAnswer((inv) async {
        capturedServerId =
            (inv.positionalArguments.first as Connection).serverId;
        return Result.ok(_playlistModel('pl1', name: 'X'));
      });

      final repo = await buildRepo(auth);
      final result = await repo.create('X');

      expect(capturedServerId, serverA);
      expect(result.tryValue, scopeId(serverA, 'pl1'));
      repo.dispose();
    });

    test('create uses the named server (the source of the selected items)', () async {
      final auth = await createAuthWithTwoServers();
      final serverB = auth.servers.where((s) => !s.isLocal).last.id;

      String? capturedServerId;
      when(
        () => subsonic.createPlaylist(
          any(),
          playlistName: any(named: 'playlistName'),
        ),
      ).thenAnswer((inv) async {
        capturedServerId =
            (inv.positionalArguments.first as Connection).serverId;
        return Result.ok(_playlistModel('pl1', name: 'X'));
      });

      final repo = await buildRepo(auth);
      final result = await repo.create('X', serverId: serverB);

      expect(capturedServerId, serverB);
      expect(result.tryValue, scopeId(serverB, 'pl1'));
      repo.dispose();
    });

    test('create falls back to local when no server is authenticated', () async {
      final auth = await createAuthWithTwoServers();
      final serverA = auth.servers.where((s) => !s.isLocal).first.id;
      // log out both authenticated servers (active first, then serverA)
      await auth.logout(true);
      await auth.setActiveServer(serverA);
      await auth.logout(true);
      await pumpEventQueue();

      String? capturedServerId;
      when(
        () => subsonic.createPlaylist(
          any(),
          playlistName: any(named: 'playlistName'),
        ),
      ).thenAnswer((inv) async {
        capturedServerId =
            (inv.positionalArguments.first as Connection).serverId;
        return Result.ok(_playlistModel('pl1', name: 'X'));
      });

      final repo = await buildRepo(auth);
      final result = await repo.create('X');

      expect(capturedServerId, AuthRepository.localServerId);
      expect(
        result.tryValue,
        scopeId(AuthRepository.localServerId, 'pl1'),
      );
      repo.dispose();
    });
  });

  group('_onAuthChanged', () {
    test('switching active server to local or adding an unauthenticated server never clears downloads', () async {
      final auth = await createAuthWithTwoServers();
      final repo = PlaylistRepository(
        subsonic: subsonic,
        auth: auth,
        db: database,
        coverRepository: coverRepo,
        songDownloader: downloader,
        songRepository: songRepo,
      );
      await pumpEventQueue();
      clearInteractions(downloader);

      await auth.setActiveServer(AuthRepository.localServerId);
      await pumpEventQueue();
      verifyNever(() => downloader.clear());

      stubServerConnect('https://three.example.com');
      await auth.connect(Uri.parse('https://three.example.com'));
      await pumpEventQueue();
      verifyNever(() => downloader.clear());

      clearInteractions(subsonic);
      final serverA = auth.servers.where((s) => !s.isLocal).first.id;
      await auth.setActiveServer(serverA);
      await pumpEventQueue();
      verify(() => subsonic.getPlaylists(any())).called(1);
      repo.dispose();
    });

    test('logging out one of two authenticated servers updates downloads instead of clearing', () async {
      final auth = await createAuthWithTwoServers();
      final repo = PlaylistRepository(
        subsonic: subsonic,
        auth: auth,
        db: database,
        coverRepository: coverRepo,
        songDownloader: downloader,
        songRepository: songRepo,
      );
      await pumpEventQueue();
      clearInteractions(downloader);

      // Active server is serverB; log it out while serverA stays logged in
      await auth.logout(true);
      await pumpEventQueue();
      verifyNever(() => downloader.clear());
      verify(() => downloader.update(true)).called(1);

      // Now switch to serverA and log out the last authenticated server
      final serverA = auth.servers.where((s) => !s.isLocal).first.id;
      await auth.setActiveServer(serverA);
      await pumpEventQueue();
      clearInteractions(downloader);

      await auth.logout(true);
      await pumpEventQueue();
      verify(() => downloader.clear()).called(1);
      repo.dispose();
    });

    test(
      'falls back cleanly when MockAuthRepository leaves servers unstubbed',
      () async {
        final mockAuth = MockAuthRepository();
        var authenticated = true;
        when(() => mockAuth.isAuthenticated).thenAnswer((_) => authenticated);
        when(() => mockAuth.activeServerId).thenReturn('srv1');
        when(() => mockAuth.con).thenReturn(
          Connection(
            baseUri: Uri.parse('https://one.example.com'),
            auth: EmptyAuth(),
            supportsPost: false,
          ),
        );

        final repo = PlaylistRepository(
          subsonic: subsonic,
          auth: mockAuth,
          db: database,
          coverRepository: coverRepo,
          songDownloader: downloader,
          songRepository: songRepo,
        );
        await pumpEventQueue();
        verifyNever(() => downloader.clear());

        authenticated = false;
        mockAuth.notifyListeners();
        await pumpEventQueue();
        verify(() => downloader.clear()).called(1);
        repo.dispose();
      },
    );
  });
}
