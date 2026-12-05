/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/common/album_grid_cell.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

// A release tile's long-press menu carries the shared Sync / Synced entry: the
// same collection record the list row shows, gated the same way (native only),
// so the two shapes cannot read as two different features.

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

Album makeAlbum({String id = 'album-1'}) => Album(
  id: id,
  name: 'Album',
  coverId: 'cover',
  releaseDate: null,
  originalDate: null,
  songs: const [],
  songCount: 0,
  displayArtist: 'Artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  version: null,
  musicBrainzId: null,
);

void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.album);
    registerFallbackValue(SyncCollectionType.album);
    registerFallbackValue(makeAlbum());
    Provider.debugCheckInvalidValueType = null;
  });

  late MockFavoritesRepository favorites;
  late MockSubsonicRepository subsonic;
  late MockPlaybackManager playback;
  late MockSongDownloader downloader;
  late MockCoverRepository cover;

  setUp(() {
    favorites = MockFavoritesRepository();
    subsonic = MockSubsonicRepository();
    playback = MockPlaybackManager();
    downloader = MockSongDownloader();
    cover = MockCoverRepository();
    // CoverArt reads the cover generation on every build; an
    // unstubbed mock would return null and break the provider.
    when(() => cover.coverGeneration(any())).thenReturn(0);

    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => favorites.addListener(any())).thenReturn(null);
    when(() => favorites.removeListener(any())).thenReturn(null);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
    when(() => downloader.addListener(any())).thenReturn(null);
    when(() => downloader.removeListener(any())).thenReturn(null);
    // the default mock is a native platform with nothing synced
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
    when(() => downloader.setCollectionSync(any(), any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => subsonic.getAlbumSongs(any()))
        .thenAnswer((_) async => const Result.ok(<Song>[]));
  });

  Future<void> pumpCell(WidgetTester tester, Album album) async {
    // a grid tile is laid out to a fixed extent; an unconstrained cell
    // overflows the test viewport and its cover menu never renders
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
          Provider<SubsonicRepository>.value(value: subsonic),
          Provider<PlaybackManager>.value(value: playback),
          ChangeNotifierProvider<SongDownloader>.value(value: downloader),
          Provider<CoverRepository>.value(value: cover),
        ],
        child: MaterialApp(
          // the desktop context menu is a fixed-width toolbar (222 px) whose
          // item labels the test's square font inflates past that width; the
          // scale keeps the labels inside it so the menu renders without a
          // test-font overflow (a device's proportional font fits anyway)
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(0.4)),
            child: child!,
          ),
          home: Scaffold(
            body: SizedBox(
              width: 240,
              height: 320,
              child: AlbumGridCell(album: album),
            ),
          ),
        ),
      ),
    );
  }

  Future<List<String>> openMenu(WidgetTester tester) async {
    // a tile carries no on-cover 3-dot button: its menu opens on the
    // long-press gesture that ContextMenuInkWell answers; the title is a
    // Text.rich so the gesture is taken on the cell itself
    await tester.longPress(find.byType(AlbumGridCell));
    await tester.pumpAndSettle();
    return find
        .byType(Text)
        .evaluate()
        .map((e) => (e.widget as Text).data)
        .whereType<String>()
        .toList();
  }

  testWidgets('an unsynced release tile offers Sync in its menu', (
    tester,
  ) async {
    await pumpCell(tester, makeAlbum());

    final titles = await openMenu(tester);

    expect(titles.contains('Sync'), isTrue);
    expect(titles.contains('Synced'), isFalse);
  });

  testWidgets('a synced release tile reads Synced', (tester) async {
    when(
      () => downloader.isCollectionSynced(SyncCollectionType.album, 'album-1'),
    ).thenReturn(true);
    await pumpCell(tester, makeAlbum());

    final titles = await openMenu(tester);

    expect(titles.contains('Synced'), isTrue);
    expect(titles.contains('Sync'), isFalse);
  });

  testWidgets('a browser release tile has no sync entry', (tester) async {
    when(() => downloader.localSyncSupported).thenReturn(false);
    await pumpCell(tester, makeAlbum());

    final titles = await openMenu(tester);

    expect(titles.contains('Sync'), isFalse);
    expect(titles.contains('Synced'), isFalse);
  });

  testWidgets('tapping Sync records the album collection request', (
    tester,
  ) async {
    await pumpCell(tester, makeAlbum());
    await openMenu(tester);

    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();

    verify(
      () => downloader.setCollectionSync(SyncCollectionType.album, 'album-1'),
    ).called(1);

    // let the success toast's timer expire
    await tester.pump(const Duration(seconds: 3));
  });
}
