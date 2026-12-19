/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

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
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/browse/browse_page.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

Song makeSong(String id, String title) => Song(
  id: id,
  coverId: '',
  title: title,
  displayArtist: 'Artist',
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
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
);

Result<SearchResult> okResults(List<Song> songs) => Result.ok((
  songs: songs,
  albums: const <Album>[],
  artists: const <Artist>[],
));

void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(FavoriteType.album);
    registerFallbackValue(FavoriteType.artist);
    registerFallbackValue(SyncCollectionType.album);
    registerFallbackValue(SyncCollectionType.artist);
  });

  late MockSubsonicRepository subsonic;
  late MockMusicFoldersRepository musicFolders;
  late MockAuthRepository auth;
  late MockLocalLibrarySource localLibrary;
  late MockServerSupport supports;
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockSongDownloader downloader;
  late MockCoverRepository cover;
  late StreamController<Set<int>> folderStream;
  late BehaviorSubject<Song?> current;
  late BehaviorSubject<PlaybackStatus> status;

  setUp(() {
    subsonic = MockSubsonicRepository();
    musicFolders = MockMusicFoldersRepository();
    auth = MockAuthRepository();
    localLibrary = MockLocalLibrarySource();
    supports = MockServerSupport();
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    downloader = MockSongDownloader();
    cover = MockCoverRepository();
    folderStream = StreamController<Set<int>>.broadcast();
    current = BehaviorSubject<Song?>.seeded(null);
    status = BehaviorSubject<PlaybackStatus>.seeded(PlaybackStatus.stopped);

    when(() => musicFolders.debounced).thenAnswer((_) => folderStream.stream);
    when(() => auth.activeServerId).thenReturn('srv1');
    when(() => localLibrary.hasFolder).thenReturn(true);
    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.getSongs).thenReturn(false);

    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => cover.coverGeneration(any())).thenReturn(0);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));

    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
    when(() => downloader.syncProgress())
        .thenAnswer((_) async => const SyncProgress());

    when(() => playback.queue).thenReturn(queue);
    when(() => playback.player).thenReturn(player);
    when(() => queue.current).thenAnswer((_) => current);
    when(() => player.playbackStatus).thenAnswer((_) => status);
  });

  tearDown(() async {
    await folderStream.close();
    await current.close();
    await status.close();
  });

  void stubServerSearch(String query, Result<SearchResult> result) {
    when(
      () =>
          subsonic.search(query, artistCount: 3, albumCount: 5, songCount: 15),
    ).thenAnswer((_) async => result);
  }

  void stubLocalSearch(String query, Result<SearchResult> result) {
    when(
      () => subsonic.search(
        query,
        artistCount: 3,
        albumCount: 5,
        songCount: 15,
        serverId: AuthRepository.localServerId,
      ),
    ).thenAnswer((_) async => result);
  }

  Widget buildPage() => MultiProvider(
    providers: [
      Provider<SubsonicRepository>.value(value: subsonic),
      ChangeNotifierProvider<MusicFoldersRepository>.value(value: musicFolders),
      ChangeNotifierProvider<AuthRepository>.value(value: auth),
      ChangeNotifierProvider<LocalLibrarySource>.value(value: localLibrary),
      ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
      ChangeNotifierProvider<SongDownloader>.value(value: downloader),
      Provider<PlaybackManager>.value(value: playback),
      Provider<CoverRepository>.value(value: cover),
    ],
    child: const MaterialApp(home: BrowsePage()),
  );

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextFormField), query);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  }

  testWidgets('initial state shows the browse grid without source headers', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('Artists'), findsOneWidget);
    expect(find.text('Releases'), findsOneWidget);
    expect(find.text('Songs'), findsOneWidget);
    expect(find.text('Genres'), findsOneWidget);
    expect(find.text('Years'), findsOneWidget);
    expect(find.text('Server'), findsNothing);
    expect(find.text('Local'), findsNothing);
  });

  testWidgets('keeps server and local results grouped and labeled', (
    tester,
  ) async {
    stubServerSearch('shared', okResults([makeSong('srv1:1', 'Shared')]));
    stubLocalSearch('shared', okResults([makeSong('local:1', 'Shared')]));
    await pumpPage(tester);

    await search(tester, 'shared');

    expect(find.text('Server'), findsOneWidget);
    expect(find.text('Local'), findsOneWidget);
    expect(find.text('Shared'), findsNWidgets(2));

    final serverHeader = tester.getTopLeft(find.text('Server')).dy;
    final localHeader = tester.getTopLeft(find.text('Local')).dy;
    final titles = find.text('Shared');
    final firstSong = tester.getTopLeft(titles.at(0)).dy;
    final secondSong = tester.getTopLeft(titles.at(1)).dy;
    expect(serverHeader, lessThan(firstSong));
    expect(firstSong, lessThan(localHeader));
    expect(localHeader, lessThan(secondSong));
  });

  testWidgets('server-only results omit the redundant Server header', (
    tester,
  ) async {
    stubServerSearch('only', okResults([makeSong('srv1:1', 'Only Server')]));
    stubLocalSearch('only', okResults(const []));
    await pumpPage(tester);

    await search(tester, 'only');

    expect(find.text('Only Server'), findsOneWidget);
    expect(find.text('Server'), findsNothing);
    expect(find.text('Local'), findsNothing);
  });

  testWidgets('server failure still shows local results without wifi_off', (
    tester,
  ) async {
    stubServerSearch('alpha', Result.error(ConnectionException()));
    stubLocalSearch('alpha', okResults([makeSong('local:1', 'Alpha Local')]));
    await pumpPage(tester);

    await search(tester, 'alpha');

    expect(find.text('Local'), findsOneWidget);
    expect(find.text('Alpha Local'), findsOneWidget);
    expect(find.byIcon(Icons.wifi_off), findsNothing);
  });

  testWidgets('both sources failing renders wifi_off', (tester) async {
    stubServerSearch('alpha', Result.error(ConnectionException()));
    stubLocalSearch('alpha', Result.error(ConnectionException()));
    await pumpPage(tester);

    await search(tester, 'alpha');

    expect(find.byIcon(Icons.wifi_off), findsOneWidget);
  });

  testWidgets('server failure with no local folder renders wifi_off', (
    tester,
  ) async {
    when(() => localLibrary.hasFolder).thenReturn(false);
    stubServerSearch('alpha', Result.error(ConnectionException()));
    await pumpPage(tester);

    await search(tester, 'alpha');

    expect(find.byIcon(Icons.wifi_off), findsOneWidget);
  });

  testWidgets('empty results from both sources render No results', (
    tester,
  ) async {
    stubServerSearch('nothing', okResults(const []));
    stubLocalSearch('nothing', okResults(const []));
    await pumpPage(tester);

    await search(tester, 'nothing');

    expect(find.text('No results'), findsOneWidget);
    expect(find.text('Server'), findsNothing);
    expect(find.text('Local'), findsNothing);
    expect(find.byIcon(Icons.wifi_off), findsNothing);
  });
}
