/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/album_info.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/album/album_page.dart';
import 'package:crossonic/ui/common/with_context_menu.dart';
import 'package:crossonic/ui/main/layout_mode.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

// The album page's own header cover is the album the user is looking at, so its
// menu carries the same Sync entry the album row and cover tile carry. The
// header cover is the only menu button on a page with no tracks, which is why
// these tests load an empty album: the entry being proved is the header's.
// The label is the collection request in SongDownloader, and a browser shows no
// entry at all.

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockCoverRepository extends Mock implements CoverRepository {}

Song makeSong(String id, {int? discNr}) => Song(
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
  discNr: discNr,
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

Album makeAlbum({
  String id = 'album-1',
  List<Song> songs = const [],
  Map<int, String> discTitles = const {},
}) =>
    Album(
      id: id,
      name: 'Album',
      coverId: 'cover',
      releaseDate: null,
      originalDate: null,
      songs: songs,
      songCount: songs.length,
      displayArtist: 'Artist',
      artists: const [],
      discTitles: discTitles,
      releaseType: ReleaseType.album,
      version: null,
      musicBrainzId: null,
    );

void main() {
  setUpAll(() {
    // the header menu reads the favorite state through `any()` matchers
    registerFallbackValue(FavoriteType.album);
    registerFallbackValue(SyncCollectionType.album);
  });

  late MockSubsonicRepository subsonic;
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockSongDownloader downloader;
  late MockServerSupport supports;
  late MockCoverRepository cover;

  setUp(() {
    subsonic = MockSubsonicRepository();
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    downloader = MockSongDownloader();
    supports = MockServerSupport();
    cover = MockCoverRepository();
    // CoverArt reads the cover generation on every build; an
    // unstubbed mock would return null and break the provider.
    when(() => cover.coverGeneration(any())).thenReturn(0);

    when(() => subsonic.getAlbum(any()))
        .thenAnswer((_) async => Result.ok(makeAlbum()));
    when(() => subsonic.getAlbumInfo(any()))
        .thenAnswer((_) async => Result.ok(AlbumInfo(description: '')));
    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.getAlternateAlbumVersions).thenReturn(false);
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));

    // the default mock is a native platform with nothing synced
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
    when(() => downloader.setCollectionSync(any(), any()))
        .thenAnswer((_) async => const Result.ok(null));

    // the disc track list builds real song rows, and a row's viewmodel reads
    // the current queue entry and the player status
    final queue = MockQueueManager();
    final player = MockPlayerManager();
    when(() => queue.current)
        .thenAnswer((_) => BehaviorSubject<Song?>.seeded(null));
    when(() => player.playbackStatus)
        .thenAnswer((_) => BehaviorSubject.seeded(PlaybackStatus.stopped));
    when(() => playback.queue).thenReturn(queue);
    when(() => playback.player).thenReturn(player);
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
        child: const MaterialApp(home: AlbumPage(albumId: 'album-1')),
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

  testWidgets('the album page header menu offers Sync', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();

    final titles = await openHeaderMenu(tester);

    expect(
      titles.contains('Sync'),
      true,
      reason: 'the album page must offer Sync',
    );
    expect(
      titles.contains('Synced'),
      false,
      reason: 'no request, no Synced label',
    );
    expect(
      titles.contains('Download'),
      false,
      reason: 'a whole album is not saved as one file',
    );
    // the same relative position as in the album row: after the favorites
    // action, before the entries that are not about the library
    expect(
      titles.indexOf('Add to favorites') < titles.indexOf('Sync'),
      true,
    );
    expect(titles.indexOf('Sync') < titles.indexOf('Add to playlist'), true);
  });

  testWidgets('the album page header reads Synced once the request exists',
      (tester) async {
    when(
      () => downloader.isCollectionSynced(
        SyncCollectionType.album,
        'album-1',
      ),
    ).thenReturn(true);

    await pumpPage(tester);
    await tester.pumpAndSettle();

    final titles = await openHeaderMenu(tester);

    expect(titles.contains('Synced'), true);
    expect(titles.contains('Sync'), false);
  });

  testWidgets('a browser album page header has no sync entry', (tester) async {
    when(() => downloader.localSyncSupported).thenReturn(false);

    await pumpPage(tester);
    await tester.pumpAndSettle();

    final titles = await openHeaderMenu(tester);

    expect(titles.contains('Sync'), false);
    expect(titles.contains('Synced'), false);
    // the rest of the header menu is untouched by the gate
    expect(titles.contains('Play'), true);
  });

  testWidgets('the header disc menu carries no sync entry', (tester) async {
    // a disc has no request kind: album-level sync covers every disc, so the
    // per-disc menu must not grow a Sync entry
    when(() => subsonic.getAlbum(any())).thenAnswer(
      (_) async => Result.ok(
        makeAlbum(
          songs: [makeSong('a', discNr: 1), makeSong('b', discNr: 1)],
          discTitles: {1: 'Disc One'},
        ),
      ),
    );

    await pumpPage(tester);
    await tester.pumpAndSettle();

    // the disc header opens its own menu. The menu is read from the widget
    // rather than from an opened popup: the popup is anchored to the narrow
    // header and its long labels overflow the test viewport, which is the
    // menu's own rendering and not the entry list under test.
    final menu = tester.widget<WithContextMenu>(
      find.ancestor(
        of: find.text('Disc One'),
        matching: find.byType(WithContextMenu),
      ),
    );
    final titles = menu.options.map((o) => o.title).toList();

    expect(titles.contains('Play'), true, reason: 'the disc menu was found');
    expect(
      titles.contains('Sync'),
      false,
      reason: 'a disc has no request kind: album sync covers every disc',
    );
    expect(titles.contains('Synced'), false);
  });
}
