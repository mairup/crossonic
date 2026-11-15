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
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/main/layout_mode.dart';
import 'package:crossonic/ui/songs/songs_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockCoverRepository extends Mock implements CoverRepository {}

class MockSongRepository extends Mock implements SongRepository {}

Song makeSong(String id) => Song(
      id: id,
      coverId: 'cover-$id',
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
      contentType: null,
      sampleRate: null,
      bitDepth: null,
      bitRate: null,
    );

void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.song);
  });

  late MockPlaybackManager playback;
  late MockSubsonicRepository subsonic;
  late MockMusicFoldersRepository musicFolders;
  late MockServerSupport supports;
  late MockSongDownloader songDownloader;
  late MockFavoritesRepository favorites;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockCoverRepository cover;
  late MockSongRepository songRepository;
  late StreamController<void> debounced;
  late BehaviorSubject<Song?> current;
  late BehaviorSubject<PlaybackStatus> status;

  setUp(() {
    playback = MockPlaybackManager();
    subsonic = MockSubsonicRepository();
    musicFolders = MockMusicFoldersRepository();
    supports = MockServerSupport();
    songDownloader = MockSongDownloader();
    favorites = MockFavoritesRepository();
    player = MockPlayerManager();
    queue = MockQueueManager();
    cover = MockCoverRepository();
    songRepository = MockSongRepository();
    debounced = StreamController<void>.broadcast();
    current = BehaviorSubject<Song?>.seeded(null);
    status = BehaviorSubject<PlaybackStatus>.seeded(PlaybackStatus.stopped);

    when(() => musicFolders.debounced).thenAnswer((_) => debounced.stream);
    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.emptySearchString).thenReturn(true);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => songDownloader.downloadFavorites).thenReturn(false);
    when(() => songDownloader.isDownloaded(any())).thenReturn(false);
    when(() => songDownloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => songRepository.localFavoriteSongs())
        .thenAnswer((_) async => <Song>[]);
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => player.playbackStatus).thenAnswer((_) => status.stream);
    when(() => queue.current).thenAnswer((_) => current.stream);
    when(
      () => songDownloader.setFavoritesDownload(any()),
    ).thenAnswer((_) async => const Result.ok(null));
    when(
      () => subsonic.getStarredSongs(),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
    when(
      () => subsonic.getRandomSongs(
        count: any(named: "count"),
        offset: any(named: "offset"),
        seed: any(named: "seed"),
      ),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
  });

  tearDown(() async {
    await debounced.close();
    await current.close();
    await status.close();
  });

  Widget buildPage({
    required String mode,
    required bool webDownload,
    bool download = false,
  }) {
    when(() => songDownloader.downloadFavorites).thenReturn(download);
    return MultiProvider(
      providers: [
        Provider<PlaybackManager>.value(value: playback),
        Provider<SubsonicRepository>.value(value: subsonic),
        ChangeNotifierProvider<MusicFoldersRepository>.value(
          value: musicFolders,
        ),
        ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
        ChangeNotifierProvider<SongDownloader>.value(value: songDownloader),
        Provider<SongRepository>.value(value: songRepository),
        Provider<CoverRepository>.value(value: cover),
        ChangeNotifierProvider<LayoutModeManager>(
          create: (_) => LayoutModeManager(),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SongsPage(mode: mode, webDownload: webDownload),
        ),
      ),
    );
  }

  testWidgets("offers the download toggle on the favorites list", (
    tester,
  ) async {
    await tester.pumpWidget(buildPage(mode: "favorites", webDownload: false));
    await tester.pumpAndSettle();

    expect(find.text("Download"), findsOneWidget);
  });

  testWidgets("shows the removal action once the list is downloaded", (
    tester,
  ) async {
    await tester.pumpWidget(
      buildPage(mode: "favorites", webDownload: false, download: true),
    );
    await tester.pumpAndSettle();

    expect(find.text("Remove downloads"), findsOneWidget);
    expect(find.text("Download"), findsNothing);
  });

  testWidgets("hides the toggle on web", (tester) async {
    await tester.pumpWidget(buildPage(mode: "favorites", webDownload: true));
    await tester.pumpAndSettle();

    expect(find.text("Download"), findsNothing);
    expect(find.text("Remove downloads"), findsNothing);
  });

  testWidgets("hides the toggle outside the favorites list", (tester) async {
    await tester.pumpWidget(buildPage(mode: "random", webDownload: false));
    await tester.pumpAndSettle();

    expect(find.text("Download"), findsNothing);
  });

  testWidgets("renders the downloaded favorites and marks the list offline", (
    tester,
  ) async {
    when(
      () => subsonic.getStarredSongs(),
    ).thenAnswer((_) async => Result.error(Exception("no connection")));
    when(
      () => songRepository.localFavoriteSongs(),
    ).thenAnswer((_) async => [makeSong("1")]);
    when(() => songDownloader.isDownloaded(any())).thenReturn(true);

    await tester.pumpWidget(buildPage(mode: "favorites", webDownload: false));
    await tester.pumpAndSettle();

    expect(find.text("Offline - showing downloaded favorites"), findsOneWidget);
    expect(find.text("Song 1"), findsOneWidget);
  });

  testWidgets("shows no offline banner when the server answers", (
    tester,
  ) async {
    when(
      () => subsonic.getStarredSongs(),
    ).thenAnswer((_) async => Result.ok([makeSong("1")]));

    await tester.pumpWidget(buildPage(mode: "favorites", webDownload: false));
    await tester.pumpAndSettle();

    expect(find.text("Offline - showing downloaded favorites"), findsNothing);
    expect(find.text("Song 1"), findsOneWidget);
  });
}
