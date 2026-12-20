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
import 'package:crossonic/data/repositories/prefetch/queue_prefetcher.dart';
import 'package:crossonic/data/repositories/settings/prefetch.dart';
import 'package:crossonic/data/repositories/settings/replay_gain.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/settings/transcoding.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/media_integration/media_integration.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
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

/// A local song source handing back fixed paths, like the local library index.
class FakeLocalSource implements LocalSongSource {
  final Map<String, String> paths = {};

  @override
  bool isDownloaded(String id) => paths.containsKey(id);

  @override
  String? getPath(String id) => paths[id];
}

/// A favorites repository with the notification behavior of the real one: the
/// in-memory state changes and every listener is notified.
class FakeFavoritesRepository extends ChangeNotifier
    implements FavoritesRepository {
  final Set<(FavoriteType, String)> favoriteIDs = {};

  final List<({FavoriteType type, String id, bool favorite})> setFavoriteCalls =
      [];

  @override
  bool isFavorite(FavoriteType type, String id) =>
      favoriteIDs.contains((type, id));

  @override
  Future<Result<void>> setFavorite(
    FavoriteType type,
    String id,
    bool favorite,
  ) async {
    setFavoriteCalls.add((type: type, id: id, favorite: favorite));
    if (favorite) {
      favoriteIDs.add((type, id));
    } else {
      favoriteIDs.remove((type, id));
    }
    notifyListeners();
    return const Result.ok(null);
  }

  @override
  void update(FavoriteType type, String id, DateTime? starred) {
    if (starred != null) {
      favoriteIDs.add((type, id));
    } else {
      favoriteIDs.remove((type, id));
    }
    notifyListeners();
  }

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
  late Future<void> Function() onFavoriteToggled;

  setUpAll(() {
    registerFallbackValue(makeSong(''));
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(Uri());
    registerFallbackValue((Song s) => Uri());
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

    when(() => auth.isAuthenticated).thenReturn(false);
    when(() => auth.hasAuthenticatedServer).thenReturn(false);
    when(() => auth.addListener(any())).thenReturn(null);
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
    ).thenAnswer((invocation) async {
      onFavoriteToggled =
          invocation.namedArguments[#onFavoriteToggled]
              as Future<void> Function();
    });
  });

  PlaybackManager createManager({LocalSongSource? localSource}) =>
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

  test(
    'tells the media integration the favorite state of the current song',
    () async {
      favorites.favoriteIDs.add((FavoriteType.song, 'b'));
      createManager();

      currentSubject.add(makeSong('a'));
      await pumpEventQueue();
      verify(() => integration.updateFavorite(false)).called(1);

      currentSubject.add(makeSong('b'));
      await pumpEventQueue();
      verify(() => integration.updateFavorite(true)).called(1);
    },
  );

  test(
    'a favorite action from the notification favorites the current song',
    () async {
      createManager();
      currentSubject.add(makeSong('a'));
      await pumpEventQueue();

      await onFavoriteToggled();

      expect(favorites.setFavoriteCalls, [
        (type: FavoriteType.song, id: 'a', favorite: true),
      ]);
      verify(() => integration.updateFavorite(true)).called(1);
    },
  );

  test(
    'a favorite action from the notification unfavorites a favorite song',
    () async {
      favorites.favoriteIDs.add((FavoriteType.song, 'a'));
      createManager();
      currentSubject.add(makeSong('a'));
      await pumpEventQueue();

      await onFavoriteToggled();

      expect(favorites.setFavoriteCalls, [
        (type: FavoriteType.song, id: 'a', favorite: false),
      ]);
      verify(() => integration.updateFavorite(false)).called(1);
    },
  );

  test('a favorite change from elsewhere updates the notification', () async {
    createManager();
    currentSubject.add(makeSong('a'));
    await pumpEventQueue();
    verifyNever(() => integration.updateFavorite(true));

    favorites.update(FavoriteType.song, 'a', DateTime.now());
    await pumpEventQueue();

    verify(() => integration.updateFavorite(true)).called(1);
  });

  test('the favorite action does nothing without a current song', () async {
    createManager();

    await onFavoriteToggled();

    expect(favorites.setFavoriteCalls, isEmpty);
  });

  test(
    'with no server authenticated, a local-library song plays from its file',
    () async {
      final local = FakeLocalSource();
      local.paths['local:uuid1'] = '/music/artist/album/01 - Song.mp3';
      when(() => auth.activeServerId).thenReturn('local');

      Uri? configured;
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
        final f =
            invocation.namedArguments[#streamUriFor] as Uri Function(Song);
        configured = f(makeSong('local:uuid1'));
      });

      // the current song is in the queue when the manager starts: its
      // construction configures the player for it
      currentSubject.add(makeSong('local:uuid1'));
      createManager(localSource: local);
      await pumpEventQueue();

      expect(configured, Uri.file('/music/artist/album/01 - Song.mp3'));
    },
  );

  test(
    'with no server authenticated, an unindexed song gets no stream',
    () async {
      when(() => auth.activeServerId).thenReturn('local');

      Uri? configured;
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
        final f =
            invocation.namedArguments[#streamUriFor] as Uri Function(Song);
        configured = f(makeSong('local:missing'));
      });

      createManager(localSource: FakeLocalSource());
      currentSubject.add(makeSong('local:missing'));
      await pumpEventQueue();

      expect(configured, Uri());
    },
  );
}
