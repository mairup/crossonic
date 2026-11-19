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
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/common/with_context_menu.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_menu_options.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_viewmodel.dart';
import 'package:crossonic/utils/app_host.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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

class MockSongDownloader extends Mock implements SongDownloader {}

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

Song makeSong(String id, {String? contentType}) => Song(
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

void main() {
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockSongDownloader downloader;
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
    registerFallbackValue(downloadChoices(makeSong('fallback')).first);
  });

  setUp(() {
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    downloader = MockSongDownloader();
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

    // the menu's Sync entry reads the file state, so the harness answers it
    // the way the row tests do: native platform, nothing downloaded
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => downloader.toggleDownload(any()))
        .thenAnswer((_) async => const Result.ok(null));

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
    downloader: downloader,
  );

  Future<List<ContextMenuOption>> menuFor(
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
    return getNowPlayingMenuOptions(captured!, vm);
  }

  void setSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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

  testWidgets('the now-playing menu offers one Download between Add to '
      'playlist and Share', (tester) async {
    currentSubject.add(makeSong('s1'));
    final vm = buildViewModel();

    final titles = (await menuFor(tester, vm)).map((o) => o.title).toList();

    expect(titles.where((t) => t == "Download").length, 1);
    // Same position as in the song rows: after Add to playlist, before Share.
    expect(titles.indexOf("Download"), titles.indexOf("Add to playlist") + 1);
    expect(titles.indexOf("Download") < titles.indexOf("Share"), true);
    expect(titles.contains("Save to Downloads…"), false);
    expect(titles.contains("Remove download"), false);
  });

  testWidgets('native now-playing menu offers the same single Download', (
    tester,
  ) async {
    currentSubject.add(makeSong('s1'));
    final vm = buildViewModel();

    final titles = (await menuFor(tester, vm)).map((o) => o.title).toList();

    // the menu is platform independent now: native saves the same one file
    expect(titles.where((t) => t == "Download").length, 1);
    expect(titles.contains("Save to Downloads…"), false);
    expect(titles.contains("Remove download"), false);
  });

  testWidgets('no Download entry while nothing is playing', (tester) async {
    final vm = buildViewModel();

    final titles = (await menuFor(tester, vm)).map((o) => o.title).toList();

    expect(titles.contains("Download"), false);
  });

  testWidgets('Download saves one file through the shared transfer', (
    tester,
  ) async {
    final song = makeSong('s1');
    currentSubject.add(song);
    final vm = buildViewModel();
    when(
      () => downloader.saveWithChoice(
        any(),
        any(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).thenAnswer((_) async => const Result<String>.ok(''));

    final options = await menuFor(tester, vm);
    options.firstWhere((o) => o.title == "Download").onSelected!();
    await tester.pumpAndSettle();

    final captured = verify(
      () => downloader.saveWithChoice(
        captureAny(),
        captureAny(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).captured;
    expect((captured[0] as Song).id, 's1');
    expect((captured[1] as DownloadChoice).label, 'MP3');
    // one file, no offline state: the row's toggle must stay untouched
    verifyNever(() => downloader.toggleDownload(any()));
    expect(find.text('Saved MP3'), findsOneWidget);
    expect(find.text('Remove download'), findsNothing);
  });

  testWidgets('the failure message of a download is shown as it is', (
    tester,
  ) async {
    currentSubject.add(makeSong('s1'));
    final vm = buildViewModel();
    when(
      () => downloader.saveWithChoice(
        any(),
        any(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).thenAnswer(
      (_) async => const Result.error(AppException('server said no')),
    );

    final options = await menuFor(tester, vm);
    options.firstWhere((o) => o.title == "Download").onSelected!();
    await tester.pumpAndSettle();

    // the card is the error surface, with a retry the user can press
    expect(find.text('server said no'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('a FLAC track asks for the format before anything is saved', (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final song = makeSong('s1', contentType: 'audio/flac');
    currentSubject.add(song);
    final vm = buildViewModel();
    when(
      () => downloader.saveWithChoice(
        any(),
        any(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).thenAnswer((_) async => const Result<String>.ok(''));

    final options = await menuFor(tester, vm);
    options.firstWhere((o) => o.title == "Download").onSelected!();
    await tester.pumpAndSettle();

    expect(find.text('FLAC'), findsOneWidget);
    expect(find.text('MP3'), findsOneWidget);
    verifyNever(() => downloader.saveToDisk(any()));

    await tester.tap(find.text('MP3'));
    await tester.pumpAndSettle();

    final captured = verify(
      () => downloader.saveWithChoice(
        captureAny(),
        captureAny(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).captured;
    expect((captured[0] as Song).id, 's1');
    expect((captured[1] as DownloadChoice).label, 'MP3');
    expect(find.text('Saved MP3'), findsOneWidget);
    verifyNever(() => downloader.toggleDownload(any()));
  });

  // The Sync entry is the same shared builder the song row uses, so the
  // now-playing menu has to read the file state and run the row's toggle, and
  // a browser must show no Sync at all while keeping its save-to-file Download.
  testWidgets('the now-playing menu offers Sync for the current track',
      (tester) async {
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.none);
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.toggleDownload(any()))
        .thenAnswer((_) async => const Result.ok(null));

    currentSubject.add(makeSong('s1'));
    final vm = buildViewModel();

    final options = await menuFor(tester, vm);
    final titles = options.map((o) => o.title).toList();

    expect(
      titles.contains('Sync'),
      true,
      reason: 'a listener can want the track offline',
    );
    expect(titles.contains('Synced'), false);
    // the same order as in the song row: Sync (library) before Download (file)
    expect(titles.indexOf('Sync') < titles.indexOf('Download'), true);

    options.firstWhere((o) => o.title == 'Sync').onSelected!();
    await tester.pump();

    verify(() => downloader.toggleDownload(any())).called(1);
  });

  testWidgets('the now-playing menu reads Synced once the file is on disk',
      (tester) async {
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.downloaded);
    when(() => downloader.localSyncSupported).thenReturn(true);

    currentSubject.add(makeSong('s1'));
    final vm = buildViewModel();

    final titles = (await menuFor(tester, vm)).map((o) => o.title).toList();

    expect(titles.contains('Synced'), true);
    expect(titles.contains('Sync'), false);
  });

  testWidgets('no Sync entry while nothing is playing', (tester) async {
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.none);
    when(() => downloader.localSyncSupported).thenReturn(true);

    final vm = buildViewModel();

    final titles = (await menuFor(tester, vm)).map((o) => o.title).toList();

    expect(titles.contains('Sync'), false);
    expect(titles.contains('Synced'), false);
  });

  testWidgets('a browser now-playing menu has no Sync entry', (tester) async {
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.none);
    when(() => downloader.localSyncSupported).thenReturn(false);

    currentSubject.add(makeSong('s1'));
    final vm = buildViewModel();

    final titles = (await menuFor(tester, vm)).map((o) => o.title).toList();

    expect(titles.contains('Sync'), false);
    // a browser keeps its save-to-file Download: the gate is on the offline
    // library, not on saving one file
    expect(titles.contains('Download'), true);
  });
}
