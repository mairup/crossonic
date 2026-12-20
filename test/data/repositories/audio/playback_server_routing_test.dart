/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/casting/device_manager.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/prefetch/queue_prefetcher.dart';
import 'package:crossonic/data/repositories/settings/prefetch.dart';
import 'package:crossonic/data/repositories/settings/replay_gain.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/settings/transcoding.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/media_integration/media_integration.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rxdart/rxdart.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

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

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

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

void main() {
  late MockAuthRepository auth;
  late MockSettingsRepository settings;
  late MockTranscodingSettings transcoding;
  late MockReplayGainSettings replayGain;
  late MockPrefetchSettings prefetch;
  late MockSubsonicRepository subsonic;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockDeviceManager device;
  late MockMediaIntegration integration;
  late MockMethodChannelService methodChannel;
  late MockQueuePrefetcher prefetcher;
  late FakeFavoritesRepository favorites;

  late BehaviorSubject<Song?> currentSubject;
  late BehaviorSubject<
    ({Song? current, Song? next, bool currentChanged, bool fromAdvance})
  >
  currentAndNextSubject;

  Connection connection(String host) => Connection(
    baseUri: Uri.parse("http://$host:4533"),
    auth: MockSubsonicAuth(),
    supportsPost: false,
  );

  setUpAll(() {
    registerFallbackValue(makeSong(''));
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(Uri());
    registerFallbackValue((Song s) => Uri());
    registerFallbackValue(<String, Iterable<String>>{});
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(Duration.zero);
  });

  setUp(() {
    auth = MockAuthRepository();
    settings = MockSettingsRepository();
    transcoding = MockTranscodingSettings();
    replayGain = MockReplayGainSettings();
    prefetch = MockPrefetchSettings();
    subsonic = MockSubsonicRepository();
    player = MockPlayerManager();
    queue = MockQueueManager();
    device = MockDeviceManager();
    integration = MockMediaIntegration();
    methodChannel = MockMethodChannelService();
    prefetcher = MockQueuePrefetcher();
    favorites = FakeFavoritesRepository();

    currentSubject = BehaviorSubject.seeded(null);
    currentAndNextSubject = BehaviorSubject.seeded((
      current: null,
      next: null,
      currentChanged: false,
      fromAdvance: false,
    ));

    when(() => auth.isAuthenticated).thenReturn(true);
    when(() => auth.hasAuthenticatedServer).thenReturn(true);
    when(() => auth.activeServerId).thenReturn("srvA");
    when(() => auth.addListener(any())).thenReturn(null);
    when(() => auth.connectionFor("srvA")).thenReturn(connection("a.example"));
    when(() => auth.connectionFor("srvB")).thenReturn(connection("b.example"));
    when(() => settings.transcoding).thenReturn(transcoding);
    when(() => settings.replayGain).thenReturn(replayGain);
    when(() => settings.prefetch).thenReturn(prefetch);
    when(() => transcoding.codec).thenReturn(TranscodingCodec.raw);
    when(() => transcoding.maxBitRate).thenReturn(320);
    when(() => replayGain.mode).thenReturn(ReplayGainMode.disabled);
    when(() => prefetch.enabled).thenReturn(false);
    when(() => player.supportsFilePlayback).thenReturn(false);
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
    when(() => subsonic.supportsFor(any()))
        .thenReturn(ServerSupport(features: ServerFeatures()));
    when(
      () => subsonic.generateQuery(
        any(),
        any(),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenAnswer(
      (i) => i.positionalArguments[0] as Map<String, Iterable<String>>,
    );
    when(
      () => subsonic.getCoverUri(
        any(),
        size: any(named: 'size'),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenReturn(Uri.parse("http://localhost/rest/getCoverArt?id=1"));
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
  });

  PlaybackManager createManager() => PlaybackManager(
    queueManager: queue,
    playerManager: player,
    deviceManager: device,
    authRepository: auth,
    settingsRepository: settings,
    subsonicRepository: subsonic,
    favoritesRepository: favorites,
    integration: integration,
    methodChannel: methodChannel,
    queuePrefetcher: prefetcher,
  );

  test(
    'a next song namespaced to server B resolves to B\'s stream base',
    () async {
      final bases = <Uri Function(Song)>[];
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
        bases.add(
          invocation.namedArguments[#streamUriFor] as Uri Function(Song),
        );
      });

      createManager();

      currentAndNextSubject.add((
        current: makeSong(scopeId("srvA", "current")),
        next: makeSong(scopeId("srvB", "next")),
        currentChanged: false,
        fromAdvance: false,
      ));
      await pumpEventQueue();

      expect(bases, isNotEmpty);
      // one resolver covers the whole queue: each song is signed by its owner
      final resolver = bases.last;
      final nextStream = resolver(makeSong(scopeId("srvB", "next")));
      expect(nextStream.host, "b.example");
      expect(nextStream.path, "/rest/stream");
      final currentStream = resolver(makeSong(scopeId("srvA", "current")));
      expect(currentStream.host, "a.example");
      verify(() => auth.connectionFor("srvB")).called(greaterThanOrEqualTo(1));
      verify(() => player.setNext(any())).called(1);
    },
  );

  test(
    'remote server songs still resolve stream and cover URIs when Local is active',
    () async {
      when(() => auth.isAuthenticated).thenReturn(false);
      when(() => auth.hasAuthenticatedServer).thenReturn(true);
      when(() => auth.activeServerId).thenReturn(AuthRepository.localServerId);

      final localSource = _FakeLocalSongSource({
        scopeId(AuthRepository.localServerId, 'u1'): '/music/track.flac',
      });
      final streamResolvers = <Uri Function(Song)>[];
      final coverResolvers = <Uri Function(Song)>[];
      when(
        () => player.configureServerURL(
          streamUriFor: any(named: 'streamUriFor'),
          coverUriFor: any(named: 'coverUriFor'),
          supportsTimeOffset: any(named: 'supportsTimeOffset'),
          supportsTimeOffsetMs: any(named: 'supportsTimeOffsetMs'),
          maxBitRate: any(named: 'maxBitRate'),
          format: any(named: 'format'),
          updateCurrentMediaItem: any(named: 'updateCurrentMediaItem'),
        ),
      ).thenAnswer((invocation) async {
        streamResolvers.add(
          invocation.namedArguments[#streamUriFor] as Uri Function(Song),
        );
        coverResolvers.add(
          invocation.namedArguments[#coverUriFor] as Uri Function(Song),
        );
      });

      PlaybackManager(
        queueManager: queue,
        playerManager: player,
        deviceManager: device,
        authRepository: auth,
        settingsRepository: settings,
        subsonicRepository: subsonic,
        favoritesRepository: favorites,
        integration: integration,
        methodChannel: methodChannel,
        queuePrefetcher: prefetcher,
        localSource: localSource,
      );
      await pumpEventQueue();

      expect(streamResolvers, isNotEmpty);
      final stream = streamResolvers.last(makeSong(scopeId("srvA", "s1")));
      expect(stream.host, "a.example");
      expect(stream.path, "/rest/stream");

      final cover = coverResolvers.last(makeSong(scopeId("srvA", "s1")));
      expect(cover.host, "a.example");
      expect(cover.path, "/rest/getCoverArt");

      final localStream = streamResolvers.last(
        makeSong(scopeId(AuthRepository.localServerId, 'u1')),
      );
      expect(localStream.scheme, 'file');
      expect(localStream.toFilePath(), '/music/track.flac');

      final localCover = coverResolvers.last(
        makeSong(scopeId(AuthRepository.localServerId, 'u1')),
      );
      expect(localCover, Uri());
    },
  );
}

class _FakeLocalSongSource implements LocalSongSource {
  final Map<String, String> _paths;
  _FakeLocalSongSource(this._paths);

  @override
  bool isDownloaded(String songId) => _paths.containsKey(songId);

  @override
  String? getPath(String songId) => _paths[songId];
}
