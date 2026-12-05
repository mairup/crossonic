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
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/common/artist_list_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

Artist makeArtist({String id = 'artist-1'}) => Artist(
  id: id,
  name: 'Artist',
  coverId: 'cover',
  albums: null,
  albumCount: 0,
  genres: const [],
);

/// The same proof as the album row: the artist menu's label is the
/// collection's record in [SongDownloader] and the entry is native-only.
void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.artist);
    registerFallbackValue(SyncCollectionType.artist);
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
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
    // the default mock is a native platform with nothing synced
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
  });

  Future<void> pumpItem(WidgetTester tester, Artist artist) =>
      tester.pumpWidget(
        MultiProvider(
          providers: [
            // the repositories that notify their listeners have to be provided
            // through their notifier provider
            ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
            Provider<SubsonicRepository>.value(value: subsonic),
            Provider<PlaybackManager>.value(value: playback),
            ChangeNotifierProvider<SongDownloader>.value(value: downloader),
            Provider<CoverRepository>.value(value: cover),
          ],
          child: MaterialApp(
            home: Scaffold(body: ArtistListItem(artist: artist)),
          ),
        ),
      );

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'the artist menu shows Sync, then Synced once the record exists',
    (tester) async {
      await pumpItem(tester, makeArtist());
      await openMenu(tester);
      expect(find.text('Sync'), findsOneWidget);
      expect(find.text('Synced'), findsNothing);

      when(
        () =>
            downloader.isCollectionSynced(
              SyncCollectionType.artist,
              'artist-1',
            ),
      ).thenReturn(true);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await pumpItem(tester, makeArtist());
      await openMenu(tester);
      expect(find.text('Synced'), findsOneWidget);
      expect(find.text('Sync'), findsNothing);
    },
  );

  testWidgets('a browser artist menu has no sync entry', (tester) async {
    when(() => downloader.localSyncSupported).thenReturn(false);
    await pumpItem(tester, makeArtist());
    await openMenu(tester);
    expect(find.text('Sync'), findsNothing);
    expect(find.text('Synced'), findsNothing);
  });
}
