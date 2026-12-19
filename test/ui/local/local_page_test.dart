/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/local/local_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

Album _album(String id, String name) => Album(
  id: id,
  coverId: id,
  name: name,
  displayArtist: 'Album Artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  songCount: 1,
  releaseDate: null,
  originalDate: null,
  version: null,
  musicBrainzId: null,
  songs: null,
);

Artist _artist(String id, String name) => Artist(
  id: id,
  coverId: id,
  name: name,
  albumCount: 1,
  genres: null,
  albums: null,
);

Song _song(String id, String title) => Song(
  id: id,
  coverId: id,
  title: title,
  displayArtist: 'Song Artist',
  artists: const [],
  album: null,
  genres: const [],
  duration: const Duration(seconds: 120),
  bpm: null,
  trackNr: 1,
  discNr: 1,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: 'audio/mpeg',
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
  suffix: 'mp3',
);

void _stubEmptyQueries(MockSubsonicRepository subsonic) {
  when(
    () => subsonic.getAlbums(
      AlbumsSortMode.recentlyAdded,
      20,
      0,
      null,
      AuthRepository.localServerId,
    ),
  ).thenAnswer((_) async => const Result.ok(<Album>[]));
  when(() => subsonic.getArtists(serverId: AuthRepository.localServerId))
      .thenAnswer((_) async => const Result.ok(<Artist>[]));
  when(
    () => subsonic.getRandomSongs(
      count: 15,
      serverId: AuthRepository.localServerId,
    ),
  ).thenAnswer((_) async => const Result.ok(<Song>[]));
}

void _stubErrorQueries(MockSubsonicRepository subsonic) {
  when(
    () => subsonic.getAlbums(
      AlbumsSortMode.recentlyAdded,
      20,
      0,
      null,
      AuthRepository.localServerId,
    ),
  ).thenAnswer((_) async => Result.error(Exception('offline')));
  when(() => subsonic.getArtists(serverId: AuthRepository.localServerId))
      .thenAnswer((_) async => Result.error(Exception('offline')));
  when(
    () => subsonic.getRandomSongs(
      count: 15,
      serverId: AuthRepository.localServerId,
    ),
  ).thenAnswer((_) async => Result.error(Exception('offline')));
}

void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(FavoriteType.album);
    registerFallbackValue(FavoriteType.artist);
    registerFallbackValue(SyncCollectionType.album);
    registerFallbackValue(SyncCollectionType.artist);
  });

  late MockLocalLibrarySource library;
  late MockSubsonicRepository subsonic;
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockSongDownloader downloader;
  late MockCoverRepository cover;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late BehaviorSubject<Song?> current;
  late BehaviorSubject<PlaybackStatus> status;

  setUp(() {
    library = MockLocalLibrarySource();
    subsonic = MockSubsonicRepository();
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    downloader = MockSongDownloader();
    cover = MockCoverRepository();
    player = MockPlayerManager();
    queue = MockQueueManager();
    current = BehaviorSubject<Song?>.seeded(null);
    status = BehaviorSubject<PlaybackStatus>.seeded(PlaybackStatus.stopped);

    when(() => library.hasFolder).thenReturn(false);
    when(() => library.scanning).thenReturn(false);
    when(() => library.folderDisplay).thenReturn('/Music');
    when(() => library.addListener(any())).thenReturn(null);
    when(() => library.removeListener(any())).thenReturn(null);
    when(() => library.pickFolder())
        .thenAnswer((_) async => const Result.ok(false));

    when(() => cover.coverGeneration(any())).thenReturn(0);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
    when(() => downloader.syncProgress())
        .thenAnswer((_) async => const SyncProgress());

    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => player.playbackStatus).thenAnswer((_) => status.stream);
    when(() => queue.current).thenAnswer((_) => current.stream);
  });

  tearDown(() async {
    await current.close();
    await status.close();
  });

  Widget buildPage() => MultiProvider(
    providers: [
      ChangeNotifierProvider<LocalLibrarySource>.value(value: library),
      Provider<SubsonicRepository>.value(value: subsonic),
      ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
      Provider<PlaybackManager>.value(value: playback),
      ChangeNotifierProvider<SongDownloader>.value(value: downloader),
      Provider<CoverRepository>.value(value: cover),
    ],
    child: const MaterialApp(home: Scaffold(body: LocalPage())),
  );

  testWidgets('unconfigured folder shows setup prompt and opens picker', (
    tester,
  ) async {
    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    expect(find.text('Local Music'), findsOneWidget);
    expect(find.text('Choose folder'), findsOneWidget);

    await tester.tap(find.text('Choose folder'));
    await tester.pumpAndSettle();

    verify(() => library.pickFolder()).called(1);
  });

  testWidgets('configured empty folder shows header and empty message', (
    tester,
  ) async {
    when(() => library.hasFolder).thenReturn(true);
    when(() => library.folderDisplay).thenReturn('/Music/My Library');
    _stubEmptyQueries(subsonic);

    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    expect(find.text('/Music/My Library'), findsOneWidget);
    expect(find.text('No local music found in this folder.'), findsOneWidget);
    expect(find.text('Choose another folder'), findsOneWidget);
  });

  testWidgets('configured folder with content shows shelves and songs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    when(() => library.hasFolder).thenReturn(true);
    when(() => library.folderDisplay).thenReturn('/Music');
    when(
      () => subsonic.getAlbums(
        AlbumsSortMode.recentlyAdded,
        20,
        0,
        null,
        AuthRepository.localServerId,
      ),
    ).thenAnswer((_) async => Result.ok([_album('local:al1', 'My Album')]));
    when(
      () => subsonic.getArtists(serverId: AuthRepository.localServerId),
    ).thenAnswer((_) async => Result.ok([_artist('local:ar1', 'My Artist')]));
    when(
      () => subsonic.getRandomSongs(
        count: 15,
        serverId: AuthRepository.localServerId,
      ),
    ).thenAnswer((_) async => Result.ok([_song('local:s1', 'My Song')]));

    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    expect(find.text('Recently Added'), findsOneWidget);
    expect(find.text('Artists'), findsOneWidget);
    expect(find.text('Songs'), findsOneWidget);
    expect(find.textContaining('My Album'), findsOneWidget);
    expect(find.textContaining('My Artist'), findsOneWidget);
    expect(find.text('My Song'), findsOneWidget);
  });

  testWidgets('scanning shows a progress bar and disables rescan', (
    tester,
  ) async {
    when(() => library.hasFolder).thenReturn(true);
    when(() => library.scanning).thenReturn(true);
    _stubEmptyQueries(subsonic);

    await tester.pumpWidget(buildPage());
    await tester.pump();
    await tester.pump();

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byTooltip('Rescan folder'), findsOneWidget);
    final rescan = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.refresh),
    );
    expect(rescan.onPressed, isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('load failure shows error and retry reloads', (tester) async {
    when(() => library.hasFolder).thenReturn(true);
    _stubErrorQueries(subsonic);

    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    expect(find.text('Could not load your local music.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    verify(
      () => subsonic.getAlbums(
        AlbumsSortMode.recentlyAdded,
        20,
        0,
        null,
        AuthRepository.localServerId,
      ),
    ).called(2);
    verify(() => subsonic.getArtists(serverId: AuthRepository.localServerId))
        .called(2);
    verify(
      () => subsonic.getRandomSongs(
        count: 15,
        serverId: AuthRepository.localServerId,
      ),
    ).called(2);
  });
}
