/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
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

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

void main() {
  late MockPlaybackManager playback;
  late MockSubsonicRepository subsonic;
  late MockMusicFoldersRepository musicFolders;
  late MockServerSupport supports;
  late MockSongDownloader songDownloader;
  late MockFavoritesRepository favorites;
  late StreamController<void> debounced;

  setUp(() {
    playback = MockPlaybackManager();
    subsonic = MockSubsonicRepository();
    musicFolders = MockMusicFoldersRepository();
    supports = MockServerSupport();
    songDownloader = MockSongDownloader();
    favorites = MockFavoritesRepository();
    debounced = StreamController<void>.broadcast();

    when(() => musicFolders.debounced).thenAnswer((_) => debounced.stream);
    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.emptySearchString).thenReturn(true);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => songDownloader.downloadFavorites).thenReturn(false);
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
}
