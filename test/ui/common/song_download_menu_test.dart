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
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/common/song_list_item.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_menu_options.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

// The per-song Download entry is one action on every platform: it saves one
// file through the platform's save dialog. These tests pin that on both a
// phone (android) and a desktop (linux) build, for both menus that carry it —
// the song row menu and the now-playing menu — because the split this replaces
// was itself platform dependent and only showed up on desktop.

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

Song makeSong(String id, {String? contentType}) => Song(
  id: id,
  coverId: '',
  title: 'Song $id',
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
  contentType: contentType,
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

/// The platforms the entry has to be identical on: a phone and a desktop.
const platforms = [TargetPlatform.android, TargetPlatform.linux];

/// Runs [body] as a build for [platform]. The override is cleared inside the
/// test body because the binding's invariant check runs before tearDown.
Future<void> onPlatform(
  TargetPlatform platform,
  Future<void> Function() body,
) async {
  debugDefaultTargetPlatformOverride = platform;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

/// Asserts the menu offers the one Download and neither of the entries the
/// old desktop split carried.
void expectOneDownload(List<String> titles, {required String menu}) {
  expect(
    titles.where((t) => t == 'Download').length,
    1,
    reason: '$menu must offer exactly one Download entry',
  );
  expect(
    titles.contains('Save to Downloads…'),
    false,
    reason: '$menu must not offer a second save entry',
  );
  expect(
    titles.contains('Remove download'),
    false,
    reason: '$menu must not offer the per-row offline toggle',
  );
}

void main() {
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockSongDownloader downloader;
  late MockCoverRepository cover;

  late BehaviorSubject<Song?> currentSubject;
  late BehaviorSubject<bool> loopingSubject;
  late BehaviorSubject<PlaybackStatus> statusSubject;
  late BehaviorSubject<Duration> positionSubject;

  setUpAll(() {
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(makeSong('fallback'));
    registerFallbackValue(Duration.zero);
    registerFallbackValue(downloadChoices(makeSong('fallback')).first);
  });

  setUp(() {
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    downloader = MockSongDownloader();
    cover = MockCoverRepository();
    // CoverArt reads the cover generation on every build; an
    // unstubbed mock would return null and break the provider.
    when(() => cover.coverGeneration(any())).thenReturn(0);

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
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    // the native row menu gates its sync entry on the downloader and reads the
    // same status the row indicator renders
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.toggleDownload(any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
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
    downloader: downloader,
  );

  /// The now-playing menu's option titles for a playing song.
  Future<List<String>> nowPlayingTitles(
    WidgetTester tester,
    NowPlayingViewModel vm,
  ) async {
    BuildContext? captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return getNowPlayingMenuOptions(captured!, vm).map((o) => o.title).toList();
  }

  /// Builds the song row with the providers its view model reads.
  Future<void> pumpSongRow(WidgetTester tester, Song song) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
          Provider<PlaybackManager>.value(value: playback),
          ChangeNotifierProvider<SongDownloader>.value(value: downloader),
          Provider<CoverRepository>.value(value: cover),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SongListItem(
              song: song,
              showPlaybackStatus: false,
              // the row's web flag only decides whether it tracks the offline
              // library status; neither value may add or rename the entry, and
              // a native build on both platforms carries false
              webDownload: false,
            ),
          ),
        ),
      ),
    );
  }

  /// The option titles of the menu that is currently open.
  List<String> menuTitles() => find
      .byType(Text)
      .evaluate()
      .map((e) => (e.widget as Text).data)
      .whereType<String>()
      .toList();

  /// The song row's rendered menu option titles.
  Future<List<String>> songRowTitles(
    WidgetTester tester,
    Song song,
    TargetPlatform platform,
  ) async {
    await pumpSongRow(tester, song);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    return menuTitles();
  }

  for (final platform in platforms) {
    testWidgets('the now-playing menu offers one Download on $platform', (
      tester,
    ) async {
      await onPlatform(platform, () async {
        currentSubject.add(makeSong('s1'));
        final vm = buildViewModel();

        final titles = await nowPlayingTitles(tester, vm);

        expectOneDownload(titles, menu: 'now-playing on $platform');
      });
    });

    testWidgets('the song row menu offers one Download on $platform', (
      tester,
    ) async {
      await onPlatform(platform, () async {
        final titles = await songRowTitles(tester, makeSong('s1'), platform);

        expectOneDownload(titles, menu: 'song row on $platform');
      });
    });

    testWidgets(
      'the song row menu labels Sync and Synced from the download state on $platform',
      (tester) async {
        await onPlatform(platform, () async {
          // an unsaved song: the row shows no indicator, the entry asks for
          // the sync
          when(() => downloader.getStatus(any()))
              .thenReturn(DownloadStatus.none);
          await pumpSongRow(tester, makeSong('s1'));
          expect(
            find.byIcon(Icons.download_for_offline_outlined).evaluate(),
            isEmpty,
            reason: 'an unsaved row has no indicator before any menu opens',
          );
          await tester.tap(find.byIcon(Icons.more_vert));
          await tester.pumpAndSettle();
          var titles = menuTitles();
          expect(
            titles.contains('Sync'),
            true,
            reason: 'an unsaved song offers Sync on $platform',
          );
          expect(
            titles.contains('Synced'),
            false,
            reason: 'the label must not claim a saved state',
          );

          // a saved song: the row keeps exactly one indicator, the menu reads
          // Synced with the filled icon and adds no second indicator
          when(() => downloader.getStatus(any()))
              .thenReturn(DownloadStatus.downloaded);
          // a fresh tree: the first menu's overlay must not linger into the
          // next measurement
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await pumpSongRow(tester, makeSong('s1'));
          expect(
            find.byIcon(Icons.download_for_offline_outlined).evaluate().length,
            1,
            reason: 'the saved row keeps its single indicator',
          );
          await tester.tap(find.byIcon(Icons.more_vert));
          await tester.pumpAndSettle();
          titles = menuTitles();
          expect(
            titles.contains('Synced'),
            true,
            reason: 'a saved song reads Synced on $platform',
          );
          expect(titles.contains('Sync'), false);
          expect(
            find.byIcon(Icons.download_for_offline).evaluate().length,
            greaterThan(0),
            reason: 'the menu marks the state with the filled icon',
          );
          expect(
            find.byIcon(Icons.download_for_offline_outlined).evaluate().length,
            1,
            reason: 'the row indicator stays the only visual indicator',
          );
        });
      },
    );

    testWidgets(
      "tapping Sync runs the row's own download toggle on $platform",
      (tester) async {
        await onPlatform(platform, () async {
          final song = makeSong('s1');
          when(() => downloader.getStatus(any()))
              .thenReturn(DownloadStatus.none);

          await pumpSongRow(tester, song);
          await tester.tap(find.byIcon(Icons.more_vert));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Sync'));
          await tester.pumpAndSettle();

          verify(() => downloader.toggleDownload(song)).called(1);
        });
      },
    );
  }
}
