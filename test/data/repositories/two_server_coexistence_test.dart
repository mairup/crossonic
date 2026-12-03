/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/casting/device_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/prefetch/queue_prefetcher.dart';
import 'package:crossonic/data/repositories/scrobble/scrobbler.dart';
import 'package:crossonic/data/repositories/settings/prefetch.dart';
import 'package:crossonic/data/repositories/settings/replay_gain.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/settings/transcoding.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/media_integration/media_integration.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/album_list2_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/albumid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/music_folder_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_info.dart';
import 'package:crossonic/data/services/opensubsonic/models/songs_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/starred2_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rxdart/rxdart.dart';

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSettingsRepository extends Mock implements SettingsRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockDeviceManager extends Mock implements DeviceManager {}

class MockMediaIntegration extends Mock implements MediaIntegration {}

class MockMethodChannelService extends Mock implements MethodChannelService {}

class MockQueuePrefetcher extends Mock implements QueuePrefetcher {}

class MockReplayGainSettings extends Mock implements ReplayGainSettings {}

class MockTranscodingSettings extends Mock implements TranscodingSettings {}

class MockPrefetchSettings extends Mock implements PrefetchSettings {}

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

Song makeSong(String id) => Song(
  id: id,
  coverId: 'c',
  title: 'T',
  displayArtist: 'A',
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

ChildModel child(String id) => ChildModel.fromJson({
  "id": id,
  "title": "Song $id",
  "isDir": false,
  "starred": "2024-01-01T00:00:00Z",
});

AlbumID3Model albumModel(String id) => AlbumID3Model.fromJson({
  "id": id,
  "name": "Album $id",
  "songCount": 1,
  "duration": 60,
  "created": "2024-01-01T00:00:00Z",
  "starred": "2024-01-01T00:00:00Z",
});

/// Two real registered servers behind one [AuthRepository] driving the
/// repositories that consume it: a raw id shared by both servers must stay
/// distinct, land on the owning server, and switching the active server must
/// only change what unscoped calls resolve to.
void main() {
  Future<void> settle() => pumpEventQueue();
  late db.Database database;
  late KeyValueRepository keyValue;
  late InMemoryEncryptedStorage storage;
  late MockSubsonicService subsonic;
  late AuthRepository auth;
  late String serverA;
  late String serverB;

  ServerInfo serverInfo() => ServerInfo(
    serverVersion: "1.0.0",
    isOpenSubsonic: true,
    subsonicVersion: "1.16.1",
    type: "navidrome",
    isCrossonic: false,
    crossonicVersion: null,
  );

  String uri(String which) => "https://$which.example.com";

  Matcher onServer(String which) =>
      predicate<Connection>((c) => c.baseUri == Uri.parse(uri(which)));

  setUpAll(() {
    registerFallbackValue(AlbumListType.random);
    registerFallbackValue(Duration.zero);
    registerFallbackValue(
      Connection(baseUri: Uri(), auth: EmptyAuth(), supportsPost: false),
    );
    registerFallbackValue(makeSong(''));
    registerFallbackValue(<String>[]);
    registerFallbackValue(<int>[]);
    registerFallbackValue(<String, Iterable<String>>{});
    registerFallbackValue(Uri());
    registerFallbackValue((Song s) => Uri());
    registerFallbackValue(EmptyAuth());
    registerFallbackValue(
      <({String songId, DateTime time, Duration listenDuration})>[],
    );
  });

  setUp(() async {
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    storage = InMemoryEncryptedStorage();
    subsonic = MockSubsonicService();

    when(() => subsonic.fetchServerInfo(any()))
        .thenAnswer((_) async => Result.ok(serverInfo()));
    when(() => subsonic.ping(any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => subsonic.getOpenSubsonicExtensions(any()))
        .thenAnswer((_) async => const Result.ok(<Never>[]));
    // the local library is registered on every start; this fixture has no
    // local favorites, so its starred list is empty
    when(
      () => subsonic.getStarred2(
        any(
          that: predicate<Connection>(
            (c) => c.serverId == AuthRepository.localServerId,
          ),
        ),
      ),
    ).thenAnswer(
      (_) async => Result.ok(Starred2Model(song: [], album: [], artist: [])),
    );

    auth = AuthRepository(
      openSubsonicService: subsonic,
      keyValueRepository: keyValue,
      database: database,
      storage: storage,
    );
    await auth.loadState();

    await auth.connect(Uri.parse(uri("one")));
    await auth.loginUsernamePassword("user", "pass");
    serverA = auth.activeServerId!;

    await auth.connect(Uri.parse(uri("two")));
    await auth.loginUsernamePassword("user", "pass");
    serverB = auth.activeServerId!;

    expect(serverA, isNot(serverB));
    expect(auth.isServerAuthenticated(serverA), isTrue);
    expect(auth.isServerAuthenticated(serverB), isTrue);
    // login notifies the auth listeners, which start unawaited favorites
    // syncs on the database: drain them before any test body runs.
    await settle();
  });

  tearDown(() async {
    await database.close();
  });

  FavoritesRepository favoritesRepo() {
    when(
      () => subsonic.star(
        any(),
        ids: any(named: "ids"),
        albumIds: any(named: "albumIds"),
        artistIds: any(named: "artistIds"),
      ),
    ).thenAnswer((_) async => const Result.ok(null));
    when(
      () => subsonic.unstar(
        any(),
        ids: any(named: "ids"),
        albumIds: any(named: "albumIds"),
        artistIds: any(named: "artistIds"),
      ),
    ).thenAnswer((_) async => const Result.ok(null));
    return FavoritesRepository(
      auth: auth,
      subsonic: subsonic,
      database: database,
    );
  }

  MusicFoldersRepository musicFoldersRepo() {
    when(() => subsonic.getMusicFolders(any())).thenAnswer(
      (_) async => Result.ok(
        MusicFoldersModel(
          musicFolder: [
            MusicFolderModel(id: 1, name: "Files", songCount: 1),
            MusicFolderModel(id: 2, name: "More", songCount: 1),
          ],
        ),
      ),
    );
    return MusicFoldersRepository(
      auth: auth,
      subsonic: subsonic,
      keyValue: keyValue,
    );
  }

  SubsonicRepository subsonicRepo() {
    final favorites = favoritesRepo();
    return SubsonicRepository(
      authRepository: auth,
      subsonicService: subsonic,
      favoritesRepository: favorites,
      songRepository: SongRepository(db: database, favorites: favorites),
      musicFoldersRepository: musicFoldersRepo(),
    );
  }

  test(
    "raw ids stay distinct and each call carries its server's raw id",
    () async {
      when(() => subsonic.getSongs(any()))
          .thenAnswer((_) async => Result.ok(SongsModel(song: [child("1")])));
      when(
        () => subsonic.getAlbumList2(
          any(),
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          musicFolderIds: any(named: "musicFolderIds"),
        ),
      ).thenAnswer(
        (_) async => Result.ok(AlbumList2Model(album: [albumModel("7")])),
      );

      final repo = subsonicRepo();

      final aSongs = (await repo.getSongs(serverId: serverA)).tryValue!;
      final bSongs = (await repo.getSongs(serverId: serverB)).tryValue!;
      expect(aSongs.single.id, scopeId(serverA, "1"));
      expect(bSongs.single.id, scopeId(serverB, "1"));
      expect(aSongs.single.id, isNot(bSongs.single.id));

      final aAlbums = (await repo.getAlbums(
        AlbumsSortMode.alphabetical,
        10,
        0,
        null,
        serverA,
      )).tryValue!;
      final bAlbums = (await repo.getAlbums(
        AlbumsSortMode.alphabetical,
        10,
        0,
        null,
        serverB,
      )).tryValue!;
      expect(aAlbums.single.id, scopeId(serverA, "7"));
      expect(bAlbums.single.id, scopeId(serverB, "7"));
      expect(aAlbums.single.id, isNot(bAlbums.single.id));

      await settle();

      verify(() => subsonic.getSongs(any(that: onServer("one")))).called(1);
      verify(() => subsonic.getSongs(any(that: onServer("two")))).called(1);
      verify(
        () => subsonic.getAlbumList2(
          any(that: onServer("one")),
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          musicFolderIds: any(named: "musicFolderIds"),
        ),
      ).called(1);
      verify(
        () => subsonic.getAlbumList2(
          any(that: onServer("two")),
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          musicFolderIds: any(named: "musicFolderIds"),
        ),
      ).called(1);
    },
  );

  test("un-starring a B favorite goes to B and keeps A's favorite", () async {
    when(() => subsonic.getStarred2(any())).thenAnswer(
      (_) async =>
          Result.ok(Starred2Model(song: [child("1")], album: [], artist: [])),
    );

    final favorites = favoritesRepo();
    await favorites.setFavorite(FavoriteType.song, scopeId(serverA, "1"), true);
    await favorites.setFavorite(FavoriteType.song, scopeId(serverB, "1"), true);
    expect(
      favorites.isFavorite(FavoriteType.song, scopeId(serverA, "1")),
      isTrue,
    );

    await favorites.setFavorite(
      FavoriteType.song,
      scopeId(serverB, "1"),
      false,
    );

    verify(
      () => subsonic.unstar(
        any(that: onServer("two")),
        ids: ["1"],
        albumIds: any(named: "albumIds"),
        artistIds: any(named: "artistIds"),
      ),
    ).called(1);
    expect(
      favorites.isFavorite(FavoriteType.song, scopeId(serverB, "1")),
      isFalse,
    );
    expect(
      favorites.isFavorite(FavoriteType.song, scopeId(serverA, "1")),
      isTrue,
    );
  });

  test("favorites from both servers appear together after a sync", () async {
    when(() => subsonic.getStarred2(any(that: onServer("one")))).thenAnswer(
      (_) async => Result.ok(
        Starred2Model(song: [child("1")], album: [albumModel("7")], artist: []),
      ),
    );
    when(() => subsonic.getStarred2(any(that: onServer("two")))).thenAnswer(
      (_) async =>
          Result.ok(Starred2Model(song: [child("1")], album: [], artist: [])),
    );

    final favorites = favoritesRepo();
    // favoritesRepo() registers a catch-all getStarred2 stub last, so the
    // per-server stubs have to be re-registered after it to take precedence.
    when(() => subsonic.getStarred2(any(that: onServer("one")))).thenAnswer(
      (_) async => Result.ok(
        Starred2Model(song: [child("1")], album: [albumModel("7")], artist: []),
      ),
    );
    when(() => subsonic.getStarred2(any(that: onServer("two")))).thenAnswer(
      (_) async =>
          Result.ok(Starred2Model(song: [child("1")], album: [], artist: [])),
    );
    auth.notifyListeners();
    await settle();
    await settle();

    expect(
      favorites.isFavorite(FavoriteType.song, scopeId(serverA, "1")),
      isTrue,
    );
    expect(
      favorites.isFavorite(FavoriteType.song, scopeId(serverB, "1")),
      isTrue,
    );
    expect(
      favorites.isFavorite(FavoriteType.album, scopeId(serverA, "7")),
      isTrue,
    );
  });

  test("a sync of server B does not prune server A's rows", () async {
    when(() => subsonic.getStarred2(any(that: onServer("one")))).thenAnswer(
      (_) async =>
          Result.ok(Starred2Model(song: [child("1")], album: [], artist: [])),
    );
    when(() => subsonic.getStarred2(any(that: onServer("two")))).thenAnswer(
      (_) async => Result.ok(Starred2Model(song: [], album: [], artist: [])),
    );

    await database.managers.favoritesTable.create(
      (o) => o(
        id: scopeId(serverA, "1"),
        type: FavoriteType.song.name,
        starred: DateTime.now(),
      ),
    );
    final favorites = favoritesRepo();

    when(() => subsonic.getStarred2(any(that: onServer("one")))).thenAnswer(
      (_) async =>
          Result.ok(Starred2Model(song: [child("1")], album: [], artist: [])),
    );
    when(() => subsonic.getStarred2(any(that: onServer("two")))).thenAnswer(
      (_) async => Result.ok(Starred2Model(song: [], album: [], artist: [])),
    );

    auth.notifyListeners();
    await settle();
    await settle();

    verify(() => subsonic.getStarred2(any(that: onServer("two"))))
        .called(greaterThanOrEqualTo(1));
    expect(
      favorites.isFavorite(FavoriteType.song, scopeId(serverA, "1")),
      isTrue,
    );
    expect(
      await database.managers.favoritesTable.get(),
      anyElement(predicate<dynamic>((r) => r.id == scopeId(serverA, "1"))),
    );
  });

  test(
    "music folder selection stays on A and getMusicFolders(B) uses B",
    () async {
      final musicFolders = musicFoldersRepo();

      await musicFolders.select(1, serverId: serverA);

      expect(musicFolders.selectedFor(serverA), {1});
      expect(musicFolders.selectedFor(serverB), isEmpty);

      final folders = (await musicFolders.getMusicFolders(serverB)).tryValue!;
      expect(folders.map((f) => f.id), [1, 2]);
      verify(() => subsonic.getMusicFolders(any(that: onServer("two"))))
          .called(1);
    },
  );

  test("a B song plays from B's stream url and scrobbles to B", () async {
    final settings = MockSettingsRepository();
    final transcoding = MockTranscodingSettings();
    final replayGain = MockReplayGainSettings();
    final prefetch = MockPrefetchSettings();
    final player = MockPlayerManager();
    final queue = MockQueueManager();
    final device = MockDeviceManager();
    final integration = MockMediaIntegration();
    final methodChannel = MockMethodChannelService();
    final prefetcher = MockQueuePrefetcher();
    final favorites = FakeFavoritesRepository();

    final currentSubject = BehaviorSubject<Song?>.seeded(null);
    final currentAndNextSubject =
        BehaviorSubject<
          ({Song? current, Song? next, bool currentChanged, bool fromAdvance})
        >.seeded((
          current: null,
          next: null,
          currentChanged: false,
          fromAdvance: false,
        ));

    when(() => settings.transcoding).thenReturn(transcoding);
    when(() => settings.replayGain).thenReturn(replayGain);
    when(() => settings.prefetch).thenReturn(prefetch);
    when(() => transcoding.codec).thenReturn(TranscodingCodec.raw);
    when(() => transcoding.maxBitRate).thenReturn(320);
    when(() => replayGain.mode).thenReturn(ReplayGainMode.disabled);
    when(() => prefetch.enabled).thenReturn(false);
    when(() => player.supportsFilePlayback).thenReturn(false);
    when(
      () => subsonic.generateQuery(
        any(),
        any(),
        constantSalt: any(named: "constantSalt"),
      ),
    ).thenAnswer(
      (i) => i.positionalArguments[0] as Map<String, Iterable<String>>,
    );
    when(
      () => subsonic.getCoverUri(
        any(),
        any(),
        size: any(named: "size"),
        constantSalt: any(named: "constantSalt"),
      ),
    ).thenAnswer((i) => Uri.parse("https://cover.invalid/cover.jpg"));
    when(() => player.stop()).thenAnswer((_) async {});
    when(() => player.applyReplayGain(any())).thenAnswer((_) async {});
    when(() => player.setNext(any())).thenAnswer((_) async {});
    when(
      () => player.setCurrent(
        any(),
        next: any(named: 'next'),
        pos: any(named: 'pos'),
      ),
    ).thenAnswer((_) async {});
    when(() => player.advance).thenAnswer((_) => const Stream<void>.empty());
    when(() => player.restartPlayback)
        .thenAnswer((_) => const Stream<Duration>.empty());
    when(() => player.unplayableMedia)
        .thenAnswer((_) => const Stream<Song>.empty());
    when(
      () => player.positionUpdateStream,
    ).thenAnswer((_) => BehaviorSubject<Duration>.seeded(Duration.zero).stream);
    when(() => player.playbackStatus).thenAnswer(
      (_) =>
          BehaviorSubject<PlaybackStatus>.seeded(PlaybackStatus.stopped).stream,
    );
    when(
      () => player.configureServerURL(
        streamUriFor: any(named: 'streamUriFor'),
        coverUriFor: any(named: 'coverUriFor'),
        supportsTimeOffset: any(named: 'supportsTimeOffset'),
        supportsTimeOffsetMs: any(named: 'supportsTimeOffsetMs'),
        maxBitRate: any(named: 'maxBitRate'),
        format: any(named: 'format'),
      ),
    ).thenAnswer((_) async {});
    when(() => queue.current).thenAnswer((_) => currentSubject.stream);
    when(() => queue.currentAndNext)
        .thenAnswer((_) => currentAndNextSubject.stream);
    when(() => queue.looping)
        .thenAnswer((_) => BehaviorSubject<bool>.seeded(false).stream);
    when(() => queue.addListener(any())).thenReturn(null);
    when(() => queue.removeListener(any())).thenReturn(null);
    when(() => prefetcher.songCached)
        .thenAnswer((_) => const Stream<Song>.empty());
    when(() => prefetcher.songRemovedFromCache)
        .thenAnswer((_) => const Stream<String>.empty());
    when(
      () => integration.ensureInitialized(
        onPlay: any(named: 'onPlay'),
        onPause: any(named: 'onPause'),
        onSeek: any(named: 'onSeek'),
        onPlayNext: any(named: 'onPlayNext'),
        onPlayPrev: any(named: 'onPlayPrev'),
        onStop: any(named: 'onStop'),
        onVolumeChanged: any(named: 'onVolumeChanged'),
        onLoopChanged: any(named: 'onLoopChanged'),
        onFavoriteToggled: any(named: 'onFavoriteToggled'),
        onVolumeUp: any(named: 'onVolumeUp'),
        onVolumeDown: any(named: 'onVolumeDown'),
      ),
    ).thenAnswer((_) async {});

    final routed = <Uri Function(Song)>[];
    when(
      () => player.configureServerURL(
        streamUriFor: any(named: 'streamUriFor'),
        coverUriFor: any(named: 'coverUriFor'),
        supportsTimeOffset: any(named: 'supportsTimeOffset'),
        supportsTimeOffsetMs: any(named: 'supportsTimeOffsetMs'),
        maxBitRate: any(named: 'maxBitRate'),
        format: any(named: 'format'),
      ),
    ).thenAnswer((invocation) async {
      routed.add(
        invocation.namedArguments[#streamUriFor] as Uri Function(Song),
      );
    });

    final scrobbled = <({Uri host, Iterable<String> ids})>[];
    when(() => subsonic.scrobble(any(), any(), any(), any()))
        .thenAnswer((invocation) async {
          final con = invocation.positionalArguments[0] as Connection;
          final entries =
              invocation.positionalArguments[1]
                  as Iterable<
                    ({String songId, DateTime time, Duration listenDuration})
                  >;
          scrobbled.add((host: con.baseUri, ids: entries.map((e) => e.songId)));
          return const Result.ok(null);
        });

    final playback = PlaybackManager(
      queueManager: queue,
      playerManager: player,
      deviceManager: device,
      authRepository: auth,
      settingsRepository: settings,
      subsonicRepository: subsonicRepo(),
      favoritesRepository: favorites,
      integration: integration,
      methodChannel: methodChannel,
      queuePrefetcher: prefetcher,
    );

    Scrobbler.enable(
      playbackManager: playback,
      database: database,
      authRepository: auth,
      subsonicService: subsonic,
    );

    currentAndNextSubject.add((
      current: makeSong(scopeId(serverA, "current")),
      next: makeSong(scopeId(serverB, "next")),
      currentChanged: false,
      fromAdvance: false,
    ));
    await pumpEventQueue();

    expect(routed, isNotEmpty);
    final nextStream = routed.last(makeSong(scopeId(serverB, "next")));
    expect(nextStream.host, "two.example.com");
    expect(nextStream.path, "/rest/stream");
    verify(() => player.setNext(any())).called(1);

    currentSubject.add(makeSong(scopeId(serverB, "song1")));
    await pumpEventQueue();

    expect(scrobbled, isNotEmpty);
    expect(scrobbled.last.host, Uri.parse(uri("two")));
    expect(scrobbled.last.ids, ["song1"]);
  });

  test(
    "switching to B routes unscoped calls to B and keeps A signed in",
    () async {
      when(
        () => subsonic.getAlbumList2(
          any(),
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          musicFolderIds: any(named: "musicFolderIds"),
        ),
      ).thenAnswer(
        (_) async => Result.ok(AlbumList2Model(album: [albumModel("7")])),
      );
      when(() => subsonic.getStarred2(any())).thenAnswer(
        (_) async => Result.ok(Starred2Model(song: [], album: [], artist: [])),
      );
      final repo = subsonicRepo();

      expect(repo.supports, isNotNull);
      final aAlbums = (await repo.getAlbums(
        AlbumsSortMode.alphabetical,
        10,
      )).tryValue!;
      expect(aAlbums.single.id, scopeId(serverB, "7"));

      await auth.setActiveServer(serverA);
      // setActiveServer fires the auth listener, which starts an unawaited
      // favorites sync on the database: drain it before the next call.
      await settle();

      final bAlbums = (await repo.getAlbums(
        AlbumsSortMode.alphabetical,
        10,
      )).tryValue!;
      expect(bAlbums.single.id, scopeId(serverA, "7"));

      await settle();

      verify(
        () => subsonic.getAlbumList2(
          any(that: onServer("two")),
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          musicFolderIds: any(named: "musicFolderIds"),
        ),
      ).called(1);
      verify(
        () => subsonic.getAlbumList2(
          any(that: onServer("one")),
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          musicFolderIds: any(named: "musicFolderIds"),
        ),
      ).called(1);
      expect(auth.isServerAuthenticated(serverA), isTrue);
      expect(auth.isServerAuthenticated(serverB), isTrue);
    },
  );
}
