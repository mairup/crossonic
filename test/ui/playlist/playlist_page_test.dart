/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/playlist/models/playlist.dart';
import 'package:crossonic/data/repositories/playlist/playlist_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/common/cover_art_decorated.dart';
import 'package:crossonic/ui/common/sync_menu_option.dart';
import 'package:crossonic/ui/main/layout_mode.dart';
import 'package:crossonic/ui/playlist/playlist_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockPlaylistRepository extends Mock implements PlaylistRepository {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

Playlist makePlaylist({bool download = false}) => Playlist(
  id: 'pl-1',
  name: 'My Playlist',
  comment: null,
  songCount: 0,
  duration: Duration.zero,
  created: DateTime(2024),
  changed: DateTime(2024),
  coverId: null,
  download: download,
);

/// The playlist page's header menu: the Sync entry is the shared one, and
/// dropping a downloaded playlist offline asks the shared confirmation before
/// the toggle runs.
void main() {
  setUpAll(() {
    registerFallbackValue(makePlaylist());
    registerFallbackValue(<String>{});
    registerFallbackValue(FavoriteType.song);
    Provider.debugCheckInvalidValueType = null;
  });

  late MockPlaylistRepository repo;
  late MockSongDownloader downloader;
  late MockPlaybackManager playback;
  late MockFavoritesRepository favorites;

  setUp(() {
    repo = MockPlaylistRepository();
    downloader = MockSongDownloader();
    playback = MockPlaybackManager();
    favorites = MockFavoritesRepository();

    when(() => repo.addListener(any())).thenReturn(null);
    when(() => repo.removeListener(any())).thenReturn(null);
    when(() => repo.refresh(
      forceRefresh: any(named: 'forceRefresh'),
      refreshIds: any(named: 'refreshIds'),
    )).thenAnswer((_) async {});
    when(() => repo.setDownload(any(), any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => downloader.addListener(any())).thenReturn(null);
    when(() => downloader.removeListener(any())).thenReturn(null);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => downloader.isDownloaded(any())).thenReturn(false);
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
  });

  void stubPlaylist(bool download) {
    when(() => repo.getPlaylist('pl-1')).thenAnswer(
      (_) async => Result.ok(
        (playlist: makePlaylist(download: download), tracks: const <Song>[]),
      ),
    );
  }

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlaylistRepository>.value(value: repo),
          Provider<PlaybackManager>.value(value: playback),
          ChangeNotifierProvider<SongDownloader>.value(value: downloader),
          ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
          ChangeNotifierProvider<LayoutModeManager>(
            create: (_) => LayoutModeManager(),
          ),
        ],
        child: MaterialApp(
          // the desktop context menu is a fixed-width toolbar whose item
          // labels the test's square font inflates; scaling text keeps them
          // inside it (a device's proportional font fits anyway)
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(0.4)),
            child: child!,
          ),
          home: const Scaffold(body: PlaylistPage(playlistId: 'pl-1')),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openHeaderMenu(WidgetTester tester) async {
    // the header's menu is the cover's context menu, opened by long-press
    await tester.longPress(find.byType(CoverArtDecorated));
    await tester.pumpAndSettle();
  }

  testWidgets('a downloaded playlist header offers Synced', (tester) async {
    stubPlaylist(true);
    await pumpPage(tester);
    await openHeaderMenu(tester);

    expect(find.text('Synced'), findsOneWidget);
  });

  testWidgets(
    'confirming the removal drops the offline copy through the view model',
    (tester) async {
      stubPlaylist(true);
      await pumpPage(tester);
      await openHeaderMenu(tester);

      await tester.tap(find.text('Synced'));
      await tester.pumpAndSettle();

      expect(find.text(playlistRemovalConfirmation), findsOneWidget);
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();

      verify(() => repo.setDownload('pl-1', false)).called(1);
    },
  );

  testWidgets('declining the removal keeps the playlist offline', (
    tester,
  ) async {
    stubPlaylist(true);
    await pumpPage(tester);
    await openHeaderMenu(tester);

    await tester.tap(find.text('Synced'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No'));
    await tester.pumpAndSettle();

    verifyNever(() => repo.setDownload(any(), any()));
  });

  testWidgets('an unsynced playlist header starts a sync without a prompt', (
    tester,
  ) async {
    stubPlaylist(false);
    await pumpPage(tester);
    await openHeaderMenu(tester);

    expect(find.text('Sync'), findsOneWidget);
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();

    // enabling needs no confirmation
    expect(find.text('Yes'), findsNothing);
    verify(() => repo.setDownload('pl-1', true)).called(1);
    await tester.pump(const Duration(seconds: 3));
  });
}
