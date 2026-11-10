/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/common/with_context_menu.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_menu_options.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_viewmodel.dart';
import 'package:crossonic/utils/app_host.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rxdart/rxdart.dart';

// Test-only access to the share_plus platform seam, so the share call can be
// intercepted. share_plus does not re-export SharePlatform.
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

// Captures what shareItem hands to the platform. Extends (not implements)
// SharePlatform so the plugin platform-interface token stays valid.
class FakeSharePlatform extends SharePlatform {
  ShareParams? shared;

  @override
  Future<ShareResult> share(ShareParams params) async {
    shared = params;
    return const ShareResult('x', ShareResultStatus.success);
  }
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

Queue makeQueue() => Queue(
  id: 'crossonic_default',
  name: 'Default',
  songCount: 0,
  currentIndex: 0,
  isDefault: true,
);

void main() {
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late FakeSharePlatform sharePlatform;

  late BehaviorSubject<Song?> currentSubject;
  late BehaviorSubject<bool> loopingSubject;
  late BehaviorSubject<PlaybackStatus> statusSubject;
  late BehaviorSubject<Duration> positionSubject;

  setUpAll(() {
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(makeSong(''));
    registerFallbackValue(Duration.zero);
    registerFallbackValue(ShareParams(text: 'x'));
  });

  setUp(() {
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    sharePlatform = FakeSharePlatform();

    currentSubject = BehaviorSubject<Song?>.seeded(null);
    loopingSubject = BehaviorSubject<bool>.seeded(false);
    statusSubject = BehaviorSubject<PlaybackStatus>.seeded(
      PlaybackStatus.stopped,
    );
    positionSubject = BehaviorSubject<Duration>.seeded(Duration.zero);

    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => playback.playNext()).thenAnswer((_) async {});
    when(() => playback.playPrev()).thenAnswer((_) async {});

    when(() => queue.current).thenAnswer((_) => currentSubject.stream);
    when(() => queue.looping).thenAnswer((_) => loopingSubject.stream);
    when(() => queue.currentQueueId).thenReturn('crossonic_default');
    when(() => queue.hasNamedQueues()).thenAnswer((_) async => false);
    when(() => queue.getCurrentQueue()).thenAnswer((_) async => makeQueue());
    when(() => queue.setLoop(any())).thenAnswer((_) async {});
    when(() => queue.add(any(), any())).thenAnswer((_) async {});

    when(() => player.playbackStatus).thenAnswer((_) => statusSubject.stream);
    when(() => player.positionUpdateStream)
        .thenAnswer((_) => positionSubject.stream);
    when(() => player.position).thenReturn(Duration.zero);
    when(() => player.bufferedPosition).thenAnswer((_) async => Duration.zero);
    when(() => player.pause()).thenAnswer((_) async {});
    when(() => player.play()).thenAnswer((_) async {});
    when(() => player.seek(any())).thenAnswer((_) async {});

    when(() => favorites.isFavorite(any(), any())).thenReturn(false);

    // shareItem's native path; the test environment is not web.
    SharePlatform.instance = sharePlatform;
  });

  tearDown(() async {
    await currentSubject.close();
    await loopingSubject.close();
    await statusSubject.close();
    await positionSubject.close();
  });

  NowPlayingViewModel buildViewModel() => NowPlayingViewModel(
    favoritesRepository: favorites,
    playbackManager: playback,
  );

  Future<List<ContextMenuOption>> menuFor(
    WidgetTester tester,
    NowPlayingViewModel vm,
  ) async {
    BuildContext? captured;
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          captured = context;
          return const SizedBox();
        },
      ),
    );
    return getNowPlayingMenuOptions(captured!, vm);
  }

  testWidgets('the now-playing menu offers Share for the current track', (
    tester,
  ) async {
    currentSubject.add(makeSong('s09'));
    final vm = buildViewModel();

    final options = await menuFor(tester, vm);
    final titles = options.map((o) => o.title).toList();

    expect(titles.contains("Share"), true);
    // Same position as in the song rows: after Add to playlist, before the
    // navigation and info entries.
    expect(titles.indexOf("Add to playlist") < titles.indexOf("Share"), true);
    expect(titles.indexOf("Share") < titles.indexOf("Info"), true);

    options.firstWhere((o) => o.title == "Share").onSelected!();
    await tester.pump();

    expect(
      sharePlatform.shared?.text,
      // the link host is build configuration (config/app_host*.json); a build
      // with no APP_HOST produces no link, so sharing is a no-op and nothing
      // is handed to the platform
      appShareHost.isEmpty ? null : 'https://$appShareHost/song/s09',
    );
  });

  testWidgets('no Share entry while nothing is playing', (tester) async {
    final vm = buildViewModel();

    final options = await menuFor(tester, vm);
    expect(options.map((o) => o.title).contains("Share"), false);
    expect(sharePlatform.shared, null);
  });
}
