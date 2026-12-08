/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockSettingsRepository extends Mock implements SettingsRepository {}

class MockHomeLayoutSettings extends Mock implements HomeLayoutSettings {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockHomeSnapshotStore extends Mock implements HomeSnapshotStore {}

class MockVersionCheckerViewModel extends Mock
    implements VersionCheckerViewModel {}

class _MainTestRoute extends PageRouteInfo<void> {
  const _MainTestRoute({List<PageRouteInfo>? children})
    : super(_MainTestRoute.name, initialChildren: children);
  static const String name = 'MainTestRoute';
  static PageInfo page = PageInfo(name, builder: (data) => const MainPage());
}

/// The real [MainPage] on the real router tree (only the tabs' root pages, no
/// deeper children): the widget whose job the tests check — the lifecycle
/// observer that reaches the live home view model, the static pointer's
/// lifetime, and the provider tree the first-run card reads through.
class _TestRouter extends RootStackRouter {
  @override
  List<AutoRoute> get routes => [
    AutoRoute(
      path: '/',
      page: _MainTestRoute.page,
      initial: true,
      children: [
        AutoRoute(
          path: 'home',
          page: const EmptyShellRoute("HomeTab"),
          children: [AutoRoute(page: HomeRoute.page, path: '')],
        ),
        AutoRoute(
          path: 'browse',
          page: const EmptyShellRoute("BrowseTab"),
          children: [AutoRoute(page: BrowseRoute.page, path: '')],
        ),
        AutoRoute(
          path: 'playlists',
          page: const EmptyShellRoute("PlaylistTab"),
          children: [AutoRoute(page: PlaylistsRoute.page, path: '')],
        ),
      ],
    ),
  ];
}

void main() {
  setUpAll(() {
    Provider.debugCheckInvalidValueType = null;
    registerFallbackValue(HomeContentOption.favoriteSongs);
    registerFallbackValue(FavoriteType.song);
  });

  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockFavoritesRepository favorites;
  late MockSongDownloader downloader;
  late MockSettingsRepository settings;
  late MockHomeLayoutSettings homeLayout;
  late MockMusicFoldersRepository musicFolders;
  late MockSubsonicRepository subsonic;
  late MockServerSupport supports;
  late MockLocalLibrarySource library;
  late MockAuthRepository auth;
  late MockVersionCheckerViewModel versionChecker;
  late MockHomeSnapshotStore snapshotStore;

  late BehaviorSubject<Song?> currentSubject;
  late BehaviorSubject<PlaybackStatus> statusSubject;
  late BehaviorSubject<bool> loopingSubject;
  late BehaviorSubject<Duration> positionUpdateSubject;
  late StreamController<void> debouncedController;

  setUp(() {
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    favorites = MockFavoritesRepository();
    downloader = MockSongDownloader();
    settings = MockSettingsRepository();
    homeLayout = MockHomeLayoutSettings();
    musicFolders = MockMusicFoldersRepository();
    subsonic = MockSubsonicRepository();
    supports = MockServerSupport();
    library = MockLocalLibrarySource();
    auth = MockAuthRepository();
    versionChecker = MockVersionCheckerViewModel();
    snapshotStore = MockHomeSnapshotStore();

    currentSubject = BehaviorSubject<Song?>.seeded(null);
    statusSubject =
        BehaviorSubject<PlaybackStatus>.seeded(PlaybackStatus.stopped);
    loopingSubject = BehaviorSubject<bool>.seeded(false);
    positionUpdateSubject = BehaviorSubject<Duration>.seeded(Duration.zero);
    debouncedController = StreamController<void>.broadcast();

    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => queue.current).thenAnswer((_) => currentSubject.stream);
    when(() => queue.looping).thenAnswer((_) => loopingSubject.stream);
    when(() => queue.currentQueueId).thenReturn('crossonic_default');
    when(() => queue.hasNamedQueues()).thenAnswer((_) async => false);
    when(() => queue.getCurrentQueue()).thenAnswer(
      (_) async => Queue(
        id: 'crossonic_default',
        name: 'Default',
        songCount: 0,
        currentIndex: 0,
        isDefault: true,
      ),
    );
    when(() => queue.addListener(any())).thenReturn(null);
    when(() => queue.removeListener(any())).thenReturn(null);
    when(() => player.playbackStatus).thenAnswer((_) => statusSubject.stream);
    when(() => player.positionUpdateStream)
        .thenAnswer((_) => positionUpdateSubject.stream);
    when(() => player.position).thenReturn(Duration.zero);
    when(() => player.bufferedPosition).thenAnswer((_) async => Duration.zero);
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);

    when(() => settings.homeLayout).thenReturn(homeLayout);
    when(() => homeLayout.selectedOptions).thenReturn([]);
    when(() => homeLayout.addListener(any())).thenReturn(null);
    when(() => homeLayout.removeListener(any())).thenReturn(null);

    when(() => musicFolders.debounced).thenAnswer((_) => debouncedController.stream);

    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => supports.musicFolders).thenReturn(false);

    when(() => library.folder).thenReturn(null);
    when(() => library.scanIfChanged()).thenAnswer((_) async => false);
    when(() => subsonic.rescanServers()).thenAnswer((_) async => 0);

    // home sections paint from a persisted snapshot; an empty cache is the
    // "no snapshot yet" state and the sections load as usual
    when(() => snapshotStore.read(any())).thenAnswer((_) async => null);
    when(
      () => snapshotStore.currentSignature(),
    ).thenAnswer((_) async => 'gen:0');
    when(
      () => snapshotStore.saveIfChanged(any(), any(), any()),
    ).thenAnswer((_) async => true);
    when(() => snapshotStore.noteRescanPass()).thenAnswer((_) async {});

    when(() => auth.serverFeatures)
        .thenReturn(ValueNotifier(ServerFeatures()));

    // the background sync display: nothing queued
    when(() => downloader.syncProgress())
        .thenAnswer((_) async => const SyncProgress());
    // the sync view model reads the folder's server binding on every refresh
    when(() => downloader.linkedServerName()).thenAnswer((_) async => null);
    when(() => downloader.addListener(any())).thenReturn(null);
    when(() => downloader.removeListener(any())).thenReturn(null);
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.syncFolderIsDefault).thenReturn(true);

    when(() => versionChecker.showUpdateSuccessful).thenReturn(false);
    when(() => versionChecker.newVersionAvailable).thenReturn(false);
    when(() => versionChecker.isOpen).thenReturn(false);
  });

  tearDown(() async {
    await currentSubject.close();
    await statusSubject.close();
    await loopingSubject.close();
    await positionUpdateSubject.close();
    await debouncedController.close();
  });

  Future<void> pumpMain(WidgetTester tester) async {
    final router = _TestRouter();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<PlaybackManager>.value(value: playback),
          ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
          ChangeNotifierProvider<SongDownloader>.value(value: downloader),
          Provider<SettingsRepository>.value(value: settings),
          ChangeNotifierProvider<MusicFoldersRepository>.value(
            value: musicFolders,
          ),
          Provider<SubsonicRepository>.value(value: subsonic),
          Provider<MultiSourceLibrary>.value(
            value: MultiSourceLibrary(
              authRepository: auth,
              subsonicRepository: subsonic,
            ),
          ),
          Provider<LocalLibrarySource>.value(value: library),
          Provider<HomeSnapshotStore>.value(value: snapshotStore),
          ChangeNotifierProvider<AuthRepository>.value(value: auth),
          ChangeNotifierProvider<VersionCheckerViewModel>.value(
            value: versionChecker,
          ),
        ],
        child: MaterialApp.router(routerConfig: router.config()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('creating the page publishes the live home view model', (
    tester,
  ) async {
    await pumpMain(tester);

    expect(MainPage.homeViewModel, isNotNull);
    expect(MainPage.homeViewModel, isA<HomeViewModel>());
  });

  testWidgets('a resume reaches the live home view model', (tester) async {
    await pumpMain(tester);
    clearInteractions(library);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    verify(() => library.scanIfChanged()).called(1);
  });

  testWidgets(
    'a resume dispatched before the first frame still triggers the check',
    (tester) async {
      // BUG A (release): on a cold start the engine can dispatch `resumed`
      // before the page's lifecycle observer exists — the event is then lost
      // and no second `resumed` ever comes. The check at view-model creation
      // must catch the foreground state so the folder rescan still runs.
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await pumpMain(tester);

      verify(() => library.scanIfChanged()).called(1);
    },
  );

  testWidgets('disposing the page clears the static pointer', (tester) async {
    await pumpMain(tester);
    expect(MainPage.homeViewModel, isNotNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    expect(MainPage.homeViewModel, isNull);
  });

  testWidgets('the first-run card on the main page reads the sync view model', (
    tester,
  ) async {
    // a fresh install: a local library exists and the folder is still the
    // app's own default, so no user folder is configured yet
    when(() => downloader.pickSyncFolder())
        .thenAnswer((_) async => const Result.ok(false));

    await pumpMain(tester);

    expect(find.text("Choose your music folder"), findsOneWidget);

    await tester.tap(find.text("Choose folder"));
    await tester.pumpAndSettle();

    verify(() => downloader.pickSyncFolder()).called(1);
  });
}
