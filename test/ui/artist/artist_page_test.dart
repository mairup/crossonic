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
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist_info.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/artist/artist_page.dart';
import 'package:crossonic/ui/common/with_context_menu.dart';
import 'package:crossonic/ui/main/layout_mode.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

// The artist page's own header cover is the artist the user is looking at, so
// its menu carries the same Sync entry the artist row and cover tile carry. The
// header cover is the only menu button on a page with no releases, which is why
// these tests load an artist with none: the entry being proved is the header's.
// The label is the collection request in SongDownloader, and a browser shows no
// entry at all.

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

Artist makeArtist({String id = 'art', List<Album>? albums}) => Artist(
  id: id,
  name: 'Artist $id',
  coverId: 'c',
  albums: albums,
  albumCount: albums?.length,
  genres: const [],
);

void main() {
  setUpAll(() {
    // the header menu reads the favorite state through `any()` matchers
    registerFallbackValue(FavoriteType.album);
    registerFallbackValue(SyncCollectionType.artist);
  });

  late MockSubsonicRepository subsonic;
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockSongDownloader downloader;
  late MockCoverRepository cover;
  late MockServerSupport supports;

  setUp(() {
    subsonic = MockSubsonicRepository();
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    downloader = MockSongDownloader();
    cover = MockCoverRepository();
    // CoverArt reads the cover generation on every build; an
    // unstubbed mock would return null and break the provider.
    when(() => cover.coverGeneration(any())).thenReturn(0);
    supports = MockServerSupport();

    // the artist page groups its releases by version support
    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.getAlternateAlbumVersions).thenReturn(false);

    when(() => subsonic.getArtist(any()))
        .thenAnswer((_) async => Result.ok(makeArtist()));
    when(() => subsonic.getArtistInfo(any()))
        .thenAnswer((_) async => Result.ok(ArtistInfo(description: null)));
    when(() => subsonic.getAppearsOn(any()))
        .thenAnswer((_) async => const Result.ok([]));
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));

    // the default mock is a native platform with nothing synced
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
    when(() => downloader.setCollectionSync(any(), any()))
        .thenAnswer((_) async => const Result.ok(null));
  });

  Future<void> pumpPage(WidgetTester tester) async {
    // the header menu needs the room a desktop window has: at the default
    // test viewport its rows overflow and the menu never renders
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          // the repositories that notify their listeners have to be provided
          // through their notifier provider
          ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
          ChangeNotifierProvider<SongDownloader>.value(value: downloader),
          ChangeNotifierProvider<LayoutModeManager>.value(
            value: LayoutModeManager(),
          ),
          Provider<SubsonicRepository>.value(value: subsonic),
          Provider<PlaybackManager>.value(value: playback),
          Provider<CoverRepository>.value(value: cover),
        ],
        child: const MaterialApp(home: ArtistPage(artistId: 'art')),
      ),
    );
  }

  Future<List<String>> openHeaderMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    return find
        .byType(Text)
        .evaluate()
        .map((e) => (e.widget as Text).data)
        .whereType<String>()
        .toList();
  }

  testWidgets('the artist page header menu offers Sync', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();

    final titles = await openHeaderMenu(tester);

    expect(
      titles.contains('Sync'),
      true,
      reason: 'the artist page must offer Sync',
    );
    expect(titles.contains('Synced'), false, reason: 'no request, no label');

    // the same relative position as in the artist row
    expect(titles.indexOf('Add to favorites') < titles.indexOf('Sync'), true);
    expect(titles.indexOf('Sync') < titles.indexOf('Add to playlist'), true);
  });

  testWidgets('the artist page header reads Synced once the request exists',
      (tester) async {
    when(
      () =>
          downloader.isCollectionSynced(SyncCollectionType.artist, 'art'),
    ).thenReturn(true);

    await pumpPage(tester);
    await tester.pumpAndSettle();

    final titles = await openHeaderMenu(tester);

    expect(titles.contains('Synced'), true);
    expect(titles.contains('Sync'), false);
  });

  testWidgets('a browser artist page header has no sync entry', (tester) async {
    when(() => downloader.localSyncSupported).thenReturn(false);

    await pumpPage(tester);
    await tester.pumpAndSettle();

    final titles = await openHeaderMenu(tester);

    expect(titles.contains('Sync'), false);
    expect(titles.contains('Synced'), false);
    // the rest of the header menu is untouched by the gate
    expect(titles.contains('Play'), true);
  });

  testWidgets('a release-type category menu carries no sync entry',
      (tester) async {
    // there is no request kind for a release type: syncing the artist covers
    // their releases, so the category divider menus must not grow a Sync entry
    final album = Album(
      id: 'a1',
      name: 'Album a1',
      coverId: 'c',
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
    final single = Album(
      id: 'a2',
      name: 'Single a2',
      coverId: 'c',
      releaseDate: null,
      originalDate: null,
      songs: const [],
      songCount: 0,
      displayArtist: 'Artist',
      artists: const [],
      discTitles: const {},
      releaseType: ReleaseType.single,
      version: null,
      musicBrainzId: null,
    );
    when(() => subsonic.getArtist(any())).thenAnswer(
      (_) async => Result.ok(makeArtist(albums: [album, single])),
    );

    await pumpPage(tester);
    await tester.pumpAndSettle();

    // the category divider ("Albums") opens its own menu, enabled only when
    // the releases span more than one release type. Like the disc header, the
    // popup is anchored to a narrow divider and overflows the test viewport,
    // so the entry list is read from the widget.
    final menu = tester.widget<WithContextMenu>(
      find.ancestor(
        of: find.text('Albums'),
        matching: find.byType(WithContextMenu),
      ),
    );
    final titles = menu.options.map((o) => o.title).toList();

    expect(
      titles.contains('Play'),
      true,
      reason: 'the category menu was found',
    );
    expect(
      titles.contains('Sync'),
      false,
      reason: 'no request kind for a release type: artist sync covers it',
    );
    expect(titles.contains('Synced'), false);
  });
}
