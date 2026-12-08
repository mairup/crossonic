/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/playlist/models/playlist.dart';
import 'package:crossonic/data/repositories/playlist/playlist_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/album_info.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/main.dart';
import 'package:crossonic/routing/router.dart';
import 'package:crossonic/routing/auth_guard.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/album/album_page.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/web_url_strategy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:rxdart/rxdart.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockNavigationResolver extends Mock implements NavigationResolver {}

class MockStackRouter extends Mock implements StackRouter {}

class MockSettingsRepository extends Mock implements SettingsRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaylistRepository extends Mock implements PlaylistRepository {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockKeyValueRepository extends Mock implements KeyValueRepository {}

class MockVersionRepository extends Mock implements VersionRepository {}

class MockVersionCheckingSettings extends Mock
    implements VersionCheckingSettings {}

class MockCoverRepository extends Mock implements CoverRepository {}

class MockHomeSnapshotStore extends Mock implements HomeSnapshotStore {}

Song _song(String id) => Song(
  id: id,
  coverId: 'cover-$id',
  title: 'Song $id',
  displayArtist: 'Artist',
  artists: const [],
  album: (id: 'a1', name: 'Test Album'),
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

Album _album(String id) => Album(
  id: id,
  name: 'Test Album',
  coverId: 'cover',
  releaseDate: null,
  originalDate: null,
  songs: [_song('s1')],
  songCount: 1,
  displayArtist: 'Artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  version: null,
  musicBrainzId: null,
);

AuthRepository _auth({
  required bool authenticated,
  bool hasServer = true,
  bool? hasAuthenticatedServer,
}) {
  final auth = MockAuthRepository();
  when(() => auth.hasServer).thenReturn(hasServer);
  when(() => auth.isAuthenticated).thenReturn(authenticated);
  when(() => auth.hasAuthenticatedServer).thenReturn(
    hasAuthenticatedServer ?? authenticated,
  );
  when(() => auth.serverUri).thenReturn(Uri.parse('https://music.example.com'));
  when(() => auth.serverFeatures).thenReturn(
    ValueNotifier(
      ServerFeatures(supportsPasswordAuth: true, supportsTokenAuth: true),
    ),
  );
  return auth;
}

// the provider graph the app pages read, backed by mocks that return empty
// results; the pages then render without touching the platform
List<SingleChildWidget> _appProviders(
  AuthRepository auth,
  SubsonicRepository subsonic,
) {
  final kv = MockKeyValueRepository();
  final settings = MockSettingsRepository();
  when(() => settings.homeLayout)
      .thenReturn(HomeLayoutSettings(keyValueRepository: kv));
  when(() => settings.versionChecking)
      .thenReturn(MockVersionCheckingSettings());

  final supports = MockServerSupport();
  when(() => subsonic.supports).thenReturn(supports);
  when(() => supports.randomSeed).thenReturn(false);
  when(() => supports.musicFolders).thenReturn(false);
  when(() => supports.getSongs).thenReturn(false);
  when(() => supports.getAlternateAlbumVersions).thenReturn(false);
  when(() => subsonic.getAlbumInfo(any()))
      .thenAnswer((_) async => Result.ok(AlbumInfo(description: null)));
  when(() => subsonic.getAlbums(any(), any(), any(), any()))
      .thenAnswer((_) async => const Result.ok(<Album>[]));
  when(
    () => subsonic.getRandomSongs(
      count: any(named: 'count'),
      seed: any(named: 'seed'),
    ),
  ).thenAnswer((_) async => const Result.ok(<Song>[]));
  when(() => subsonic.getStarredSongs())
      .thenAnswer((_) async => const Result.ok(<Song>[]));
  when(() => subsonic.getAlbum(any()))
      .thenAnswer((_) async => Result.ok(_album('a1')));
  when(() => subsonic.getSong(any())).thenAnswer(
    (inv) async => Result.ok(_song(inv.positionalArguments[0] as String)),
  );
  // the home viewmodel's resume leg rescans the servers; the chrome platform
  // fires onResumed at boot, so the stub has to answer
  when(() => subsonic.rescanServers()).thenAnswer((_) async => 0);

  final musicFolders = MockMusicFoldersRepository();
  final debounced = StreamController<void>.broadcast();
  when(() => musicFolders.debounced).thenAnswer((_) => debounced.stream);

  final favorites = MockFavoritesRepository();
  when(() => favorites.isFavorite(any(), any())).thenReturn(false);
  when(() => favorites.addListener(any())).thenReturn(null);
  when(() => favorites.removeListener(any())).thenReturn(null);

  final playlists = MockPlaylistRepository();
  when(() => playlists.addListener(any())).thenReturn(null);
  when(() => playlists.removeListener(any())).thenReturn(null);
  when(() => playlists.getPlaylists())
      .thenAnswer((_) async => const Result.ok(<Playlist>[]));
  // the update page loads the playlist it edits; a missing one is handled
  when(() => playlists.getPlaylist(any()))
      .thenAnswer((_) async => const Result.ok(null));

  final localLibrary = MockLocalLibrarySource();
  when(() => localLibrary.folder).thenReturn(null);

  final downloader = MockSongDownloader();
  when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
  when(() => downloader.localSyncSupported).thenReturn(true);
  // MainPage builds the sync viewmodel for the home page's folder rule, so the
  // harness has to answer the settings reads it does
  when(() => downloader.syncProgress())
      .thenAnswer((_) async => const SyncProgress());
  // the view model refreshes the folder's server binding with the progress
  when(() => downloader.linkedServerName()).thenAnswer((_) async => null);
  when(() => downloader.syncFolderIsDefault).thenReturn(true);
  // the album and artist page headers read the collection request, so the
  // harness has to answer it as the other mocks do
  when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
  when(() => downloader.setCollectionSync(any(), any()))
      .thenAnswer((_) async => const Result.ok(null));
  when(() => downloader.addListener(any())).thenReturn(null);
  when(() => downloader.removeListener(any())).thenReturn(null);

  final player = MockPlayerManager();
  _lastPlayer = player;
  when(() => player.playbackStatus)
      .thenAnswer((_) => BehaviorSubject.seeded(PlaybackStatus.stopped).stream);
  when(() => player.positionUpdateStream)
      .thenAnswer((_) => BehaviorSubject.seeded(Duration.zero).stream);
  when(() => player.position).thenReturn(Duration.zero);
  when(() => player.bufferedPosition).thenAnswer((_) async => Duration.zero);

  final queue = MockQueueManager();
  _lastQueue = queue;
  when(() => queue.current)
      .thenAnswer((_) => BehaviorSubject<Song?>.seeded(null).stream);
  when(() => queue.looping)
      .thenAnswer((_) => BehaviorSubject.seeded(false).stream);
  when(() => queue.addListener(any())).thenReturn(null);
  when(() => queue.removeListener(any())).thenReturn(null);
  when(() => queue.hasNamedQueues()).thenAnswer((_) async => false);
  when(() => queue.getCurrentQueue()).thenAnswer(
    (_) async => Queue(
      id: 'default',
      name: 'Default',
      songCount: 0,
      currentIndex: 0,
      isDefault: true,
    ),
  );
  when(() => queue.currentQueueId).thenReturn('default');
  when(() => queue.replace(any(), any())).thenAnswer((_) async {});

  final playback = MockPlaybackManager();
  when(() => playback.player).thenReturn(player);
  when(() => playback.queue).thenReturn(queue);

  final versionSettings = MockVersionCheckingSettings();
  when(() => versionSettings.externallyDisabled).thenReturn(false);
  final versionVM = VersionCheckerViewModel(
    keyValue: kv,
    versionRepo: MockVersionRepository(),
    settings: versionSettings,
  );

  final cover = MockCoverRepository();
  // CoverArt reads the cover generation on every build; an unstubbed mock
  // would return null and break the provider.
  when(() => cover.coverGeneration(any())).thenReturn(0);

  // the home sections read the merged library: with no registered servers
  // every merged read resolves to an empty section without touching mocks
  when(() => auth.servers).thenReturn(<ServerConfig>[]);

  // home sections paint from a persisted snapshot; an empty cache is the
  // "no snapshot yet" state and the sections load as usual
  final snapshotStore = MockHomeSnapshotStore();
  when(() => snapshotStore.read(any())).thenAnswer((_) async => null);
  when(
    () => snapshotStore.currentSignature(),
  ).thenAnswer((_) async => 'gen:0');
  when(
    () => snapshotStore.saveIfChanged(any(), any(), any()),
  ).thenAnswer((_) async => true);
  when(() => snapshotStore.noteRescanPass()).thenAnswer((_) async {});

  return [
    Provider<AuthRepository>.value(value: auth),
    Provider<SettingsRepository>.value(value: settings),
    Provider<SubsonicRepository>.value(value: subsonic),
    Provider<MultiSourceLibrary>.value(
      value: MultiSourceLibrary(
        authRepository: auth,
        subsonicRepository: subsonic,
      ),
    ),
    Provider<HomeSnapshotStore>.value(value: snapshotStore),
    Provider<MusicFoldersRepository>.value(value: musicFolders),
    Provider<FavoritesRepository>.value(value: favorites),
    Provider<PlaylistRepository>.value(value: playlists),
    Provider<SongDownloader>.value(value: downloader),
    Provider<LocalLibrarySource>.value(value: localLibrary),
    Provider<PlaybackManager>.value(value: playback),
    Provider<VersionCheckerViewModel>.value(value: versionVM),
    Provider<VersionRepository>.value(value: MockVersionRepository()),
    Provider<CoverRepository>.value(value: cover),
  ];
}

Future<RouterConfig> pumpApp(
  WidgetTester tester,
  AuthRepository auth,
  AppRouter router, {
  DeepLinkBuilder? deepLinkBuilder,
  bool settle = true,
}) async {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        (call) async => call.method == 'check' ? ['wifi'] : null,
      );
  final subsonic = MockSubsonicRepository();
  final config = router.config(deepLinkBuilder: deepLinkBuilder);
  await tester.pumpWidget(
    MultiProvider(
      providers: _appProviders(auth, subsonic),
      child: MaterialApp.router(routerConfig: config),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // the album page keeps scheduling frames, so pumpAndSettle never
    // returns once a deep link lands on it
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
  return config;
}

/// Boots the app at [address], the way a browser reload does: the address is
/// what the page was opened with, and the router resolves it as the initial
/// route.
Future<AppRouter> pumpColdBoot(WidgetTester tester, String address) async {
  final auth = _auth(authenticated: true);
  final router = AppRouter(
    authRepository: auth,
    browserLocation: () => Uri.parse(address),
  );
  await pumpApp(
    tester,
    auth,
    router,
    deepLinkBuilder: router.deepLink,
    settle: false,
  );
  return router;
}

PageRouteInfo? _findByName(PageRouteInfo route, String name) {
  if (route.routeName == name) return route;
  for (final child in route.initialChildren ?? const []) {
    final found = _findByName(child, name);
    if (found != null) return found;
  }
  return null;
}

void main() {
  setUpAll(() {
    registerFallbackValue(AlbumsSortMode.random);
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(SyncCollectionType.album);
    // the harness provides mock repositories that are ChangeNotifier
    // subclasses; addListener is stubbed on each of them
    Provider.debugCheckInvalidValueType = null;
  });

  late AppRouter router;

  setUp(() {
    router = AppRouter(authRepository: MockAuthRepository());
  });

  test('rootedTabRoutes roots a tab shell matched from a deep URL', () {
    final matches = router.matcher.match('/home/artist/abc')!;
    final routes = rootedTabRoutes(matches);

    final homeTab = routes
        .map((r) => _findByName(r, 'HomeTab'))
        .nonNulls
        .single;
    expect(homeTab.initialChildren!.first.routeName, HomeRoute.name);
    expect(homeTab.initialChildren!.last.routeName, ArtistRoute.name);
    expect(
      homeTab.initialChildren!.last.rawPathParams,
      containsPair('id', 'abc'),
    );
  });

  test('rootedTabRoutes leaves an already rooted tab untouched', () {
    final matches = router.matcher.match('/home')!;
    final routes = rootedTabRoutes(matches);

    final homeTab = routes
        .map((r) => _findByName(r, 'HomeTab'))
        .nonNulls
        .single;
    expect(homeTab.initialChildren!.map((c) => c.routeName), [HomeRoute.name]);
  });

  test('rootedTabRoutes roots every tab shell independently', () {
    final matches = router.matcher.match('/playlists/playlist/p-1')!;
    final routes = rootedTabRoutes(matches);

    final playlistTab = routes
        .map((r) => _findByName(r, 'PlaylistTab'))
        .nonNulls
        .single;
    expect(playlistTab.initialChildren!.first.routeName, PlaylistsRoute.name);
    expect(playlistTab.initialChildren!.last.routeName, PlaylistRoute.name);
  });

  test('rootedTabRoutes leaves non-tab routes untouched', () {
    final matches = router.matcher.match('/settings')!;
    final routes = rootedTabRoutes(matches);

    expect(routes.single.routeName, SettingsRoute.name);
    expect(routes.single.hasChildren, isFalse);
  });

  test('share link paths map to the home tab routes', () {
    expect(shareLinkTabPath('/release/abc'), '/home/release/abc');
    expect(shareLinkTabPath('/artist/xyz'), '/home/artist/xyz');
    expect(shareLinkTabPath('/song/12%2F34'), '/home/song/12%2F34');
    expect(shareLinkTabPath('/playlist/42'), '/home/playlist/42');
    // Navidrome playlist ids are alphanumeric strings, not numbers
    expect(
      shareLinkTabPath('/playlist/6QzMHMo3TU7RTxXDT7CYhG'),
      '/home/playlist/6QzMHMo3TU7RTxXDT7CYhG',
    );
  });

  test('non-share paths map to nothing', () {
    expect(shareLinkTabPath(''), isNull);
    expect(shareLinkTabPath('/release'), isNull);
    expect(shareLinkTabPath('/release/'), isNull);
    expect(shareLinkTabPath('/release/a/b'), isNull);
    expect(shareLinkTabPath('/playlist/create'), isNull);
    expect(shareLinkTabPath('/playlist/update/5'), isNull);
    expect(shareLinkTabPath('/foo/bar'), isNull);
  });

  test('a share link roots the home tab at its root route', () {
    final routes = router.shareLinkRoutes('/release/abc')!;

    final homeTab = routes
        .map((r) => _findByName(r, 'HomeTab'))
        .nonNulls
        .single;
    expect(homeTab.initialChildren!.first.routeName, HomeRoute.name);
    expect(homeTab.initialChildren!.last.routeName, AlbumRoute.name);
    expect(
      homeTab.initialChildren!.last.rawPathParams,
      containsPair('id', 'abc'),
    );
  });

  test('a song share link keeps the decoded id as one segment', () {
    final routes = router.shareLinkRoutes('/song/12%2F34')!;

    final song = routes
        .map((r) => _findByName(r, SongRoute.name))
        .nonNulls
        .single;
    expect(song.rawPathParams, containsPair('id', '12/34'));
  });

  test('malformed share links match nothing', () {
    expect(router.shareLinkRoutes('/foo/bar'), isNull);
    expect(router.shareLinkRoutes('/foo/bar/baz'), isNull);
    // top-level routes are not tab children: the whitelist leaves them to
    // the existing prefix-less branches, not to a home-tab stack
    expect(router.shareLinkRoutes('/settings'), isNull);
    expect(router.shareLinkRoutes('/queue'), isNull);
  });

  test('canonical tab URLs resolve to the home-tab routes', () {
    // the app reports these tabless paths; opening them must resolve to the
    // tab-rooted route, the tab root kept in the stack
    for (final entry in {
      '/releases': AlbumsRoute.name,
      '/artists': ArtistsRoute.name,
      '/songs': SongsRoute.name,
      '/genres': GenresRoute.name,
      '/years': YearsRoute.name,
      '/bpm': BpmRoute.name,
      '/playlist/create': CreatePlaylistRoute.name,
      '/playlist/update/5': UpdatePlaylistRoute.name,
    }.entries) {
      final routes = router.shareLinkRoutes(entry.key)!;
      final homeTab = routes
          .map((r) => _findByName(r, 'HomeTab'))
          .nonNulls
          .single;
      expect(homeTab.initialChildren!.first.routeName, HomeRoute.name);
      expect(homeTab.initialChildren!.last.routeName, entry.value);
      if (entry.key == '/playlist/update/5') {
        expect(
          homeTab.initialChildren!.last.rawPathParams,
          containsPair('id', '5'),
        );
      }
    }
  });

  test('a share link while logged out is stored for after login', () {
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(false);
    // a server exists but is not signed in: on web there is no local source,
    // so the guard shows login and the link waits for it
    when(() => auth.hasServer).thenReturn(true);
    when(() => auth.hasAuthenticatedServer).thenReturn(false);
    final r = AppRouter(authRepository: auth, isWeb: true);

    r.resolveShareLink('/release/abc');

    final pending = r.takePendingShareLink()!;
    final album = pending
        .map((x) => _findByName(x, AlbumRoute.name))
        .nonNulls
        .single;
    expect(album.rawPathParams, containsPair('id', 'abc'));
    expect(r.takePendingShareLink(), isNull);
  });

  test('a share link while logged in is not stored as pending', () {
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(true);
    when(() => auth.hasServer).thenReturn(true);
    final r = AppRouter(authRepository: auth);

    expect(r.resolveShareLink('/release/abc'), isNotNull);

    expect(r.takePendingShareLink(), isNull);
  });

  testWidgets('a cold-start share link routes to the item exactly once', (
    tester,
  ) async {
    // the router handles the launch link as the initial RouteInformation;
    // the page must be built once, not torn down and rebuilt by a second
    // navigation
    final routes = AppRouter(authRepository: _auth(authenticated: true))
        .shareLinkRoutes('/release/abc')!;
    _albumBuilds = 0;
    final stub = ShareLinkStubRouter();
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: stub.config(deepLinkBuilder: (_) => DeepLink(routes)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Album page'), findsOneWidget);
    expect(find.text('Home Screen'), findsNothing);
    expect(_albumBuilds, 1);
  });

  testWidgets(
    'a share link while logged out keeps the auth page and records the target',
    (tester) async {
      // web: no local source, so a logged-out user is on the login page and
      // the link target waits for the sign-in
      final auth = _auth(authenticated: false);
      final router = AppRouter(authRepository: auth, isWeb: true);
      await pumpApp(tester, auth, router);

      final usernameField = find.byKey(const ValueKey('username'));
      expect(usernameField, findsOneWidget);
      final form = tester.element(usernameField);

      router.shareLinkDeepLink(
        Uri.parse('https://crossonic.mairup.space/release/abc'),
      );
      await tester.pumpAndSettle();

      // the login form is not torn down: the same field element is alive
      expect(tester.element(usernameField), same(form));
      expect(router.currentPath, '/auth/login');

      final pending = router.takePendingShareLink()!;
      final album = pending
          .map((x) => _findByName(x, AlbumRoute.name))
          .nonNulls
          .single;
      expect(album.rawPathParams, containsPair('id', 'abc'));
      expect(router.takePendingShareLink(), isNull);
    },
  );

  testWidgets('a cold-start share link is applied from the launch intent', (
    tester,
  ) async {
    // Flutter reports '/' as the initial route on Android, so the launch
    // link reaches the app only as the first event app_links emits when
    // the stream is subscribed. The listener must navigate it.
    final auth = _auth(authenticated: true);
    final router = AppRouter(authRepository: auth);
    await pumpApp(tester, auth, router);

    final launch = StreamController<Uri>();
    listenShareLinks(launch.stream, router.shareLinkDeepLink);
    launch.add(Uri.parse('https://crossonic.mairup.space/release/abc'));

    // bounded settle: the album page keeps scheduling frames, so
    // pumpAndSettle never returns
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Test Album'), findsOneWidget);
    expect(router.currentPath, '/home/release/abc');
    await launch.close();
  });

  testWidgets(
    'a cold-start share link while logged out lands on the item after login',
    (tester) async {
      // web: the logged-out user signs in first, then the recorded target
      // applies
      final auth = _auth(authenticated: false);
      final router = AppRouter(authRepository: auth, isWeb: true);
      await pumpApp(tester, auth, router);

      final launch = StreamController<Uri>();
      listenShareLinks(launch.stream, router.shareLinkDeepLink);
      launch.add(Uri.parse('https://crossonic.mairup.space/release/abc'));
      await tester.pump();

      // the login form is not torn down: the target is recorded for login
      final usernameField = find.byKey(const ValueKey('username'));
      expect(usernameField, findsOneWidget);

      when(() => auth.isAuthenticated).thenReturn(true);
      when(() => auth.loginUsernamePassword(any(), any()))
          .thenAnswer((_) async => const Result.ok(null));
      await tester.enterText(usernameField, 'mai');
      await tester.enterText(find.byKey(const ValueKey('password')), 'secret');
      await tester.tap(find.widgetWithText(SubmitButton, 'Sign in'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(find.text('Test Album'), findsOneWidget);
      expect(router.currentPath, '/home/release/abc');
      expect(router.takePendingShareLink(), isNull);
      await launch.close();
    },
  );

  testWidgets(
    'the pending share link is applied after login and consumed once',
    (tester) async {
      // web: the target is recorded while logged out and applied on sign-in
      final auth = _auth(authenticated: false);
      final router = AppRouter(authRepository: auth, isWeb: true);
      await pumpApp(tester, auth, router);

      router.shareLinkDeepLink(
        Uri.parse('https://crossonic.mairup.space/release/abc'),
      );

      when(() => auth.isAuthenticated).thenReturn(true);
      when(() => auth.loginUsernamePassword(any(), any()))
          .thenAnswer((_) async => const Result.ok(null));
      await tester.enterText(find.byKey(const ValueKey('username')), 'mai');
      await tester.enterText(find.byKey(const ValueKey('password')), 'secret');
      await tester.tap(find.widgetWithText(SubmitButton, 'Sign in'));
      // bounded settle: the album page keeps scheduling frames, so
      // pumpAndSettle never returns
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // the login handler applied the recorded target, and the target is
      // consumed: a second take finds nothing
      expect(find.text('Test Album'), findsOneWidget);
      expect(router.currentPath, '/home/release/abc');
      expect(router.takePendingShareLink(), isNull);
    },
  );

  testWidgets('an invalid share link opens home without throwing', (
    tester,
  ) async {
    final auth = _auth(authenticated: true);
    final router = AppRouter(authRepository: auth);
    await pumpApp(tester, auth, router);

    router.shareLinkDeepLink(
      Uri.parse('https://crossonic.mairup.space/foo/bar'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Recently added releases'), findsOneWidget);
  });

  testWidgets('a link from a host the app does not claim routes by path', (
    tester,
  ) async {
    // Android delivers only links for the host the intent filter declares,
    // but a link reaches the app through other paths too (a browser tab,
    // an in-app web view, a link typed into a share sheet). The app
    // resolves links by path and never by host, so a link pointing at the
    // other deployment must route the item, not crash.
    final auth = _auth(authenticated: true);
    final router = AppRouter(authRepository: auth);
    await pumpApp(tester, auth, router);

    router.shareLinkDeepLink(
      Uri.parse('https://music.mairup.space/release/abc'),
    );
    // bounded settle: the album page keeps scheduling frames
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Test Album'), findsOneWidget);
    expect(router.currentPath, '/home/release/abc');
  });

  testWidgets('a web page opened with a share link starts on the item', (
    tester,
  ) async {
    // The web build serves hash URLs, so the initial platform link the
    // router sees is the fragment alone. The address the page was opened
    // with is what has to resolve, through the same deep-link builder the
    // app wires in main(). Pumps the real boot: the router handles its
    // initial route information exactly as it does in a browser.
    const address = 'https://crossonic.mairup.space/release/abc';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse(address),
    );
    await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
      settle: false,
    );

    expect(find.text('Test Album'), findsOneWidget);
    expect(router.currentPath, '/home/release/abc');
    // the address stays exactly as opened: the URL the app writes for the
    // resulting stack is the canonical path, tab prefix stripped, nothing
    // appended
    expect(canonicalWebPath(router.currentPath), '/release/abc');
  });

  testWidgets(
    'a web page opened with a share link while logged out lands on the item',
    (tester) async {
      const address = 'https://crossonic.mairup.space/release/abc';
      final auth = _auth(authenticated: false);
      final router = AppRouter(
        authRepository: auth,
        browserLocation: () => Uri.parse(address),
        isWeb: true,
      );
      await pumpApp(tester, auth, router, deepLinkBuilder: router.deepLink);

      // the guard shows the login form and the address target is recorded
      final usernameField = find.byKey(const ValueKey('username'));
      expect(usernameField, findsOneWidget);

      when(() => auth.isAuthenticated).thenReturn(true);
      when(() => auth.loginUsernamePassword(any(), any()))
          .thenAnswer((_) async => const Result.ok(null));
      await tester.enterText(usernameField, 'mai');
      await tester.enterText(find.byKey(const ValueKey('password')), 'secret');
      await tester.tap(find.widgetWithText(SubmitButton, 'Sign in'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(find.text('Test Album'), findsOneWidget);
      expect(router.currentPath, '/home/release/abc');
      expect(router.takePendingShareLink(), isNull);
    },
  );

  testWidgets('with no real server the app starts on home without a login', (
    tester,
  ) async {
    final auth = _auth(authenticated: false, hasServer: false);
    final router = AppRouter(authRepository: auth);
    await pumpApp(tester, auth, router);

    expect(router.currentPath, '/home');
    expect(find.byKey(const ValueKey('username')), findsNothing);
    expect(find.text('Connect Server'), findsNothing);
  });

  testWidgets('with no real server browse renders from the local index', (
    tester,
  ) async {
    final auth = _auth(authenticated: false, hasServer: false);
    final router = AppRouter(authRepository: auth);
    await pumpApp(tester, auth, router);

    router.push(const BrowseRoute());
    await tester.pumpAndSettle();

    expect(router.currentPath, '/browse');
    expect(find.byKey(const ValueKey('username')), findsNothing);
  });

  testWidgets(
    'with no real server a detail page renders from the local index',
    (tester) async {
      final auth = _auth(authenticated: false, hasServer: false);
      final router = AppRouter(authRepository: auth);
      await pumpApp(tester, auth, router);

      router.push(AlbumRoute(albumId: 'a1'));
      await tester.pumpAndSettle();

      expect(router.currentPath, '/home/release/a1');
      expect(find.byType(AlbumPage), findsOneWidget);
    },
  );

  testWidgets('with no real server the login page is bounced to home', (
    tester,
  ) async {
    final auth = _auth(authenticated: false, hasServer: false);
    final router = AppRouter(authRepository: auth);
    await pumpApp(tester, auth, router);

    router.push(const LoginRoute());
    await tester.pumpAndSettle();

    expect(router.currentPath, '/home');
    expect(find.byKey(const ValueKey('username')), findsNothing);
  });

  test('with no real server the guard admits every non-login route', () {
    final auth = _auth(authenticated: false, hasServer: false);
    final guard = AuthGuard(authRepository: auth);
    for (final name in [
      HomeRoute.name,
      BrowseRoute.name,
      AlbumsRoute.name,
      ArtistsRoute.name,
      AlbumRoute.name,
      ArtistRoute.name,
      PlaylistRoute.name,
    ]) {
      final resolver = MockNavigationResolver();
      final router = MockStackRouter();
      when(() => resolver.routeName).thenReturn(name);
      when(() => resolver.next(any())).thenReturn(null);
      when(() => resolver.nextOrBack(any())).thenReturn(null);

      guard.onNavigation(resolver, router);

      verify(() => resolver.next(true)).called(1);
      verifyNever(() => router.replaceAll(any()));
    }
    // connect server is the way to add a server, so it is admitted even with
    // none registered yet
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(ConnectServerRoute.name);
    when(() => resolver.isReevaluating).thenReturn(false);
    when(() => resolver.next(any())).thenReturn(null);

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(true)).called(1);
  });

  test('with a server registered the guard still admits connect server', () {
    final auth = _auth(authenticated: true, hasServer: true);
    final guard = AuthGuard(authRepository: auth);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(ConnectServerRoute.name);
    when(() => resolver.isReevaluating).thenReturn(false);
    when(() => resolver.next(any())).thenReturn(null);

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(true)).called(1);
    verifyNever(() => router.replaceAll(any()));
  });

  test('a re-evaluation moves connect server to login once a server exists', () {
    // BUG-1 (web picker-Connect dead end): addServer registers the server and
    // notifies listeners before connect returns, so the router re-evaluates
    // its guards while the user is still on Connect Server. The connect flow
    // navigates to Login on success; a stale re-evaluation that keeps
    // Connect Server strands the user there while the address is already
    // /auth/login. With a server registered and no session yet, the
    // re-evaluation must redirect to Login instead of admitting ConnectServer.
    final auth = _auth(authenticated: false, hasServer: true);
    final guard = AuthGuard(authRepository: auth);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(ConnectServerRoute.name);
    when(() => resolver.isReevaluating).thenReturn(true);
    when(() => resolver.next(any())).thenReturn(null);
    when(() => router.replaceAll(any())).thenAnswer((_) async {});

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(false)).called(1);
    verify(() => router.replaceAll([const LoginRoute()])).called(1);
  });

  test('a re-evaluation keeps connect server with no server registered', () {
    // a fresh install has no server yet, so a re-evaluation must still admit
    // Connect Server: it is the only way to add the first one
    final auth = _auth(authenticated: false, hasServer: false);
    final guard = AuthGuard(authRepository: auth);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(ConnectServerRoute.name);
    when(() => resolver.isReevaluating).thenReturn(true);
    when(() => resolver.next(any())).thenReturn(null);

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(true)).called(1);
    verifyNever(() => router.replaceAll(any()));
  });

  test('a re-evaluation keeps connect server for a signed-in user', () {
    // "Add server" runs while signed in; a re-evaluation must not bounce it
    final auth = _auth(authenticated: true, hasServer: true);
    final guard = AuthGuard(authRepository: auth);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(ConnectServerRoute.name);
    when(() => resolver.isReevaluating).thenReturn(true);
    when(() => resolver.next(any())).thenReturn(null);

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(true)).called(1);
    verifyNever(() => router.replaceAll(any()));
  });

  test('with no real server the guard bounces login to the app root', () {
    final auth = _auth(authenticated: false, hasServer: false);
    final guard = AuthGuard(authRepository: auth);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(LoginRoute.name);
    when(() => resolver.next(any())).thenReturn(null);
    when(() => router.replaceAll(any())).thenAnswer((_) async {});

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(false)).called(1);
    verify(() => router.replaceAll([const MainRoute()])).called(1);
  });

  test('an unauthenticated active server does not bounce on native', () {
    // merged home: the local library is always a browsable source on native,
    // so a server that is registered but not signed in must not force the
    // login page on a user who is not signing into it right now
    final auth = _auth(authenticated: false, hasServer: true);
    final guard = AuthGuard(authRepository: auth);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(HomeRoute.name);
    when(() => resolver.next(any())).thenReturn(null);

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(true)).called(1);
    verifyNever(() => router.replaceAll(any()));
  });

  test('web with another authenticated server does not bounce', () {
    // the active server is signed out but a second one is signed in, so the
    // merged home still has a source to render on web
    final auth = _auth(
      authenticated: false,
      hasServer: true,
      hasAuthenticatedServer: true,
    );
    final guard = AuthGuard(authRepository: auth, isWeb: true);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(HomeRoute.name);
    when(() => resolver.next(any())).thenReturn(null);

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(true)).called(1);
    verifyNever(() => router.replaceAll(any()));
  });

  test('web with no authenticated server bounces to login', () {
    // web has no local source: with nothing signed in there is nothing to
    // browse, so the login page is the only way in
    final auth = _auth(
      authenticated: false,
      hasServer: true,
      hasAuthenticatedServer: false,
    );
    final guard = AuthGuard(authRepository: auth, isWeb: true);
    final resolver = MockNavigationResolver();
    final router = MockStackRouter();
    when(() => resolver.routeName).thenReturn(HomeRoute.name);
    when(() => resolver.next(any())).thenReturn(null);
    when(() => router.replaceAll(any())).thenAnswer((_) async {});

    guard.onNavigation(resolver, router);

    verify(() => resolver.next(false)).called(1);
    verify(() => router.replaceAll([const LoginRoute()])).called(1);
  });

  testWidgets('a web page opened without a share link starts on home', (
    tester,
  ) async {
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('https://crossonic.mairup.space/'),
    );
    await pumpApp(tester, auth, router, deepLinkBuilder: router.deepLink);

    expect(router.currentPath, '/home');
  });

  testWidgets('a web page opened with a malformed share link starts on home', (
    tester,
  ) async {
    // a path the tree cannot match, even prefix-less, is not a target
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () =>
          Uri.parse('https://crossonic.mairup.space/foo/bar'),
    );
    await pumpApp(tester, auth, router, deepLinkBuilder: router.deepLink);

    expect(router.currentPath, '/home');
  });

  testWidgets(
    'a cold-start canonical list address lands on the tab-rooted list',
    (tester) async {
      // the app reports '/releases' for the home-tab releases list; opening
      // that address must resolve to the list, with the tab root in the stack
      const address = 'https://crossonic.mairup.space/releases';
      final auth = _auth(authenticated: true);
      final router = AppRouter(
        authRepository: auth,
        browserLocation: () => Uri.parse(address),
      );
      await pumpApp(
        tester,
        auth,
        router,
        deepLinkBuilder: router.deepLink,
        settle: false,
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(router.currentPath, '/home/releases');
      expect(canonicalWebPath(router.currentPath), '/releases');
    },
  );

  testWidgets('the web address is applied once, not on every later deep link', (
    tester,
  ) async {
    // the address path stays in the URL while only the fragment changes
    // with in-app navigation; re-reading it on a later link would make
    // the shared item impossible to leave
    const address = 'https://crossonic.mairup.space/release/abc';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse(address),
    );
    await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
      settle: false,
    );
    expect(router.currentPath, '/home/release/abc');

    // a non-initial platform link (browser back to home) ignores the
    // address the page was opened with
    router.navigatePath('/home');
    await tester.pumpAndSettle();

    expect(router.currentPath, '/home');
  });

  testWidgets('a cold-start canonical song address lands on its album', (
    tester,
  ) async {
    // the canonical song address round-trips through the same deep-link
    // path as a share link; the app shows the album and writes the
    // canonical URL of the location it displays
    const address = 'https://crossonic.mairup.space/song/s1';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse(address),
    );
    await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
      settle: false,
    );

    expect(find.text('Test Album'), findsOneWidget);
    expect(canonicalWebPath(router.currentPath), '/release/a1');
  });

  testWidgets('in-app navigation from a tab writes the canonical URL', (
    tester,
  ) async {
    // opening an album from the home grid must put the canonical address
    // in the browser, not the tab-prefixed internal path
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('https://crossonic.mairup.space/'),
    );
    await pumpApp(tester, auth, router, deepLinkBuilder: router.deepLink);

    router.navigatePath('/home/release/abc');
    // bounded settle: the album page keeps scheduling frames
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Test Album'), findsOneWidget);
    expect(canonicalWebPath(router.currentPath), '/release/abc');
  });

  testWidgets('browser back and forward move between canonical URLs', (
    tester,
  ) async {
    const host = 'https://crossonic.mairup.space';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('$host/release/abc'),
    );
    final config = await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
      settle: false,
    );
    expect(find.text('Test Album'), findsOneWidget);

    // back: leaving the item writes the canonical home address
    router.navigatePath('/home');
    await tester.pumpAndSettle();
    expect(find.text('Recently added releases'), findsOneWidget);
    expect(canonicalWebPath(router.currentPath), '/');

    // forward: the browser reports the canonical address as the platform
    // location; drive the parse -> delegate path Flutter's Router itself uses
    final parsed = await config.routeInformationParser!.parseRouteInformation(
      RouteInformation(uri: Uri.parse('$host/release/abc')),
    );
    await config.routerDelegate.setNewRoutePath(parsed);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Test Album'), findsOneWidget);
    expect(canonicalWebPath(router.currentPath), '/release/abc');
  });

  testWidgets('a song share link resolves to its album and queues the track', (
    tester,
  ) async {
    // songs have no page of their own: the link resolves the song to its
    // album, opens the album and replaces the queue with the album, the
    // shared song current, so play continues from it
    final auth = _auth(authenticated: true);
    final router = AppRouter(authRepository: auth);
    await pumpApp(tester, auth, router);

    router.shareLinkDeepLink(
      Uri.parse('https://crossonic.mairup.space/song/s1'),
    );
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Test Album'), findsOneWidget);
    expect(router.currentPath, '/home/release/a1');

    final calls = verify(() => _lastQueue!.replace(captureAny(), captureAny()))
        .captured;
    expect((calls[0] as List).map((s) => (s as Song).id), ['s1']);
    expect(calls[1], 0);
    // the queue is readied, not started: the spec's rule is that a share
    // link never autoplays, the user presses play
    verifyNever(() => _lastPlayer!.playOnNextMediaChange());
  });

  testWidgets('a canonical tab URL cold start lands on that tab', (
    tester,
  ) async {
    // the app reports '/settings' for the settings page; opening the reported
    // URL must resolve to that page, not to home
    const address = 'https://crossonic.mairup.space/settings';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse(address),
    );
    await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
      settle: false,
    );

    expect(router.currentPath, '/settings');
  });

  testWidgets('a canonical tab URL arriving at runtime lands on that tab', (
    tester,
  ) async {
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('https://crossonic.mairup.space/'),
    );
    await pumpApp(tester, auth, router, deepLinkBuilder: router.deepLink);

    router.shareLinkDeepLink(
      Uri.parse('https://crossonic.mairup.space/settings'),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(router.currentPath, '/settings');
  });

  test('config keeps a caller neglectWhen rule on top of its own', () {
    // the app's canonical-report suppression must not replace the rule its
    // caller gives it
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('https://crossonic.mairup.space/'),
    );
    final config = router.config(
      neglectWhen: (location) => location == '/sentinel',
    );
    final provider =
        config.routeInformationProvider! as AutoRouteInformationProvider;
    expect(provider.neglectIf!('/sentinel'), isTrue);
    expect(provider.neglectIf!('/other'), isFalse);
  });

  test('a canonical report of the engine URL is suppressed', () {
    // the engine address is injected like browserLocation so the report
    // suppression rule is testable off web
    final router = AppRouter(
      authRepository: _auth(authenticated: true),
      browserPath: () => '/release/x',
    );
    final provider =
        router.config().routeInformationProvider!
            as AutoRouteInformationProvider;
    // the first report passes: it writes the history serialCount on the
    // entry the app opened on, which is what makes a later pop recognisable
    expect(provider.neglectIf!('/home/release/x'), isFalse);
    expect(provider.neglectIf!('/home/release/x'), isTrue);
    expect(provider.neglectIf!('/home'), isFalse);
  });

  test('a report is suppressed only on the entry the app wrote', () {
    // the engine path is a mutable stub: the report sequence is driven off
    // web. The first report of a location writes its entry's serialCount, so
    // it must run; a re-report whose canonical form is the engine path the
    // app last wrote is suppressed; a report of a new location must run
    var engine = '/';
    final router = AppRouter(
      authRepository: _auth(authenticated: true),
      browserPath: () => engine,
    );
    final provider =
        router.config().routeInformationProvider!
            as AutoRouteInformationProvider;

    expect(provider.neglectIf!('/home/releases?mode=x'), isFalse);
    engine = '/releases';
    expect(provider.neglectIf!('/home/releases?mode=x'), isTrue);
    expect(provider.neglectIf!('/home'), isFalse);
    engine = '/';
    expect(provider.neglectIf!('/home'), isTrue);
  });

  testWidgets('a hash URL from the pre-canonical release resolves', (
    tester,
  ) async {
    // URLs shared before the canonical deploy carry the target in the
    // fragment (/#/release/abc); the address path is '/', so the fragment
    // must be read first
    const address = 'https://crossonic.mairup.space/#/release/abc';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse(address),
    );
    await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
      settle: false,
    );

    expect(find.text('Test Album'), findsOneWidget);
    expect(router.currentPath, '/home/release/abc');
  });

  testWidgets('a pop to the boot entry returns the home tab to its root', (
    tester,
  ) async {
    // the parser builds the pop to the boot entry in two shapes: with the
    // root shell segment (the live app) and with none (the test binding). The
    // delegate must route both to the home tab root: the detail route the app
    // pushed first is popped, and the app reports the home tab.
    final auth = _auth(authenticated: true);
    final router = AppRouter(authRepository: auth);
    final config = await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
    );
    expect(router.currentPath, '/home');

    // navigate into the home tab's detail route, as clicking a release does
    router.navigatePath('/home/release/abc');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final tabsRouter = router.innerRouterOf<TabsRouter>(MainRoute.name)!;
    final homeStack = tabsRouter.stackRouterOfIndex(0)!;
    expect(router.currentPath, '/home/release/abc');
    expect(homeStack.stack.length, greaterThan(1));

    // the parser's live shape: the pop carries the root shell segment
    final segments = router.matcher.match('/')!;
    await config.routerDelegate.setNewRoutePath(
      UrlState(Uri.parse('/'), segments),
    );
    await tester.pumpAndSettle();

    expect(router.currentPath, '/home');
    // the detail route is gone: the home tab stack is the root route alone
    expect(homeStack.stack.map((r) => r.name), [HomeRoute.name]);

    // the same pop with no segments lands on the same home root
    router.navigatePath('/home/release/abc');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(homeStack.stack.length, greaterThan(1));
    await config.routerDelegate.setNewRoutePath(
      UrlState(Uri.parse('/'), const []),
    );
    await tester.pumpAndSettle();

    expect(router.currentPath, '/home');
    expect(homeStack.stack.map((r) => r.name), [HomeRoute.name]);
  });

  testWidgets('a cold start at the tree create address opens the form', (
    tester,
  ) async {
    // the create form is a tab child, so its tree address carries the tab
    // prefix. playlist/:id must not swallow that address: it would open a
    // playlist whose id is the literal 'create' and show an empty page.
    final router = await pumpColdBoot(
      tester,
      'https://crossonic.mairup.space/home/playlist/create',
    );

    expect(find.text('Create'), findsOneWidget);
    expect(router.currentPath, '/home/playlist/create');
    expect(canonicalWebPath(router.currentPath), '/playlist/create');
  });

  testWidgets('a cold start at the canonical create address opens the form', (
    tester,
  ) async {
    // the tabless address is the one the app writes to the browser
    final router = await pumpColdBoot(
      tester,
      'https://crossonic.mairup.space/playlist/create',
    );

    expect(find.text('Create'), findsOneWidget);
    expect(router.currentPath, '/home/playlist/create');
  });

  testWidgets('a cold start at the tree update address opens the form', (
    tester,
  ) async {
    final router = await pumpColdBoot(
      tester,
      'https://crossonic.mairup.space/home/playlist/update/5',
    );

    expect(find.text('Update'), findsOneWidget);
    expect(router.currentPath, '/home/playlist/update/5');
    expect(canonicalWebPath(router.currentPath), '/playlist/update/5');
  });

  testWidgets('a cold start at the canonical update address opens the form', (
    tester,
  ) async {
    final router = await pumpColdBoot(
      tester,
      'https://crossonic.mairup.space/playlist/update/5',
    );

    expect(find.text('Update'), findsOneWidget);
    expect(router.currentPath, '/home/playlist/update/5');
  });

  testWidgets('in-app navigation to create playlist writes the canonical URL', (
    tester,
  ) async {
    // the address bar is written from the location the router reports: the
    // report must happen, and its canonical form (what the web URL strategy
    // puts in the browser) must be the address the reload test boots at
    const host = 'https://crossonic.mairup.space';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('$host/'),
    );
    final config = await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
    );

    router.navigatePath('/home/playlist/create');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Create'), findsOneWidget);
    final reported = config.routeInformationProvider!.value!.uri.path;
    expect(reported, '/home/playlist/create');
    expect(canonicalWebPath(reported), '/playlist/create');
  });

  testWidgets('browser back and forward move over the create-playlist URL', (
    tester,
  ) async {
    // the history a browser holds after opening the form from the app root:
    // a pop to the boot entry must leave the form, and the pop back to the
    // form's canonical address must restore it
    const host = 'https://crossonic.mairup.space';
    final auth = _auth(authenticated: true);
    final router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('$host/'),
    );
    final config = await pumpApp(
      tester,
      auth,
      router,
      deepLinkBuilder: router.deepLink,
    );

    router.navigatePath('/home/playlist/create');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Create'), findsOneWidget);

    // back: the browser reports the boot entry as the platform location,
    // the same parse -> delegate path a real pop takes
    var parsed = await config.routeInformationParser!.parseRouteInformation(
      RouteInformation(uri: Uri.parse('$host/')),
    );
    await config.routerDelegate.setNewRoutePath(parsed);
    await tester.pumpAndSettle();

    expect(find.text('Create'), findsNothing);
    expect(router.currentPath, '/home');
    expect(canonicalWebPath(router.currentPath), '/');

    // forward: the browser reports the canonical address the app wrote
    parsed = await config.routeInformationParser!.parseRouteInformation(
      RouteInformation(uri: Uri.parse('$host/playlist/create')),
    );
    await config.routerDelegate.setNewRoutePath(parsed);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Create'), findsOneWidget);
    expect(canonicalWebPath(router.currentPath), '/playlist/create');
  });

  // Scoped detail URLs: the app writes <serverUuid>:<rawId> into the address
  // bar, so a reload must resolve the scoped form, not only the raw-id share
  // link. Regression: on web the path package runs in url style, where a
  // ':'-bearing segment reads as a scheme-bearing URL and the join dropped the
  // kind segment, so /release/<uuid>:<id> matched no detail route and reloaded
  // to home (see shareLinkTabPath).
  const scopedRelease =
      '550e8400-e29b-41d4-a716-446655440000:5D0mLXk5bnMMudM39o8RNY';
  const scopedArtist =
      '550e8400-e29b-41d4-a716-446655440000:5D0mLXk5bnMMudM39o8RNY';
  const scopedPlaylist =
      '550e8400-e29b-41d4-a716-446655440000:6QzMHMo3TU7RTxXDT7CYhG';

  test('scoped share ids keep their kind segment in the tab path', () {
    expect(
      shareLinkTabPath('/release/$scopedRelease'),
      '/home/release/$scopedRelease',
    );
    expect(
      shareLinkTabPath('/artist/$scopedArtist'),
      '/home/artist/$scopedArtist',
    );
    expect(
      shareLinkTabPath('/playlist/$scopedPlaylist'),
      '/home/playlist/$scopedPlaylist',
    );
    // a percent-encoded colon (some browsers and tools encode ':') keeps the
    // kind segment too
    const encoded =
        '550e8400-e29b-41d4-a716-446655440000%3A5D0mLXk5bnMMudM39o8RNY';
    expect(shareLinkTabPath('/release/$encoded'), '/home/release/$encoded');
  });

  test('scoped share links resolve to their detail route', () {
    final album = router
        .shareLinkRoutes('/release/$scopedRelease')!
        .map((r) => _findByName(r, AlbumRoute.name))
        .nonNulls
        .single;
    expect(album.rawPathParams, containsPair('id', scopedRelease));

    final artist = router
        .shareLinkRoutes('/artist/$scopedArtist')!
        .map((r) => _findByName(r, ArtistRoute.name))
        .nonNulls
        .single;
    expect(artist.rawPathParams, containsPair('id', scopedArtist));

    final playlist = router
        .shareLinkRoutes('/playlist/$scopedPlaylist')!
        .map((r) => _findByName(r, PlaylistRoute.name))
        .nonNulls
        .single;
    expect(playlist.rawPathParams, containsPair('id', scopedPlaylist));
  });

  testWidgets('a web reload of a scoped release address opens the album', (
    tester,
  ) async {
    // the scoped form the app itself writes must reload to the album, exactly
    // like the raw-id share link, and the address it rewrites stays canonical
    final routed = await pumpColdBoot(
      tester,
      'https://crossonic.mairup.space/release/$scopedRelease',
    );
    expect(routed.currentPath, '/home/release/$scopedRelease');
    expect(
      canonicalWebPath(routed.currentPath),
      '/release/$scopedRelease',
    );
    expect(find.text('Test Album'), findsOneWidget);
  });
}

int _albumBuilds = 0;

// the queue mock the last pumped app was built with, for call assertions
MockQueueManager? _lastQueue;

// the player mock the last pumped app was built with, for call assertions
MockPlayerManager? _lastPlayer;

// a router mirroring the real tab tree with stub pages that count their
// builds, so a double navigation is observable
class ShareLinkStubRouter extends RootStackRouter {
  @override
  List<AutoRoute> get routes => [
    AutoRoute(
      path: '/',
      page: PageInfo(MainRoute.name, builder: (d) => const AutoRouter()),
      initial: true,
      children: [
        AutoRoute(
          path: 'home',
          page: PageInfo('HomeTab', builder: (d) => const AutoRouter()),
          children: [
            AutoRoute(
              path: '',
              page: PageInfo(
                HomeRoute.name,
                builder: (d) =>
                    const Scaffold(body: Center(child: Text('Home Screen'))),
              ),
            ),
            AutoRoute(
              path: 'release/:id',
              page: PageInfo(
                AlbumRoute.name,
                builder: (d) {
                  _albumBuilds++;
                  return const Scaffold(
                    body: Center(child: Text('Album page')),
                  );
                },
              ),
            ),
          ],
        ),
      ],
    ),
  ];
}
