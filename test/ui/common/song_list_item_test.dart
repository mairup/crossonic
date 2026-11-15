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
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/common/song_list_item.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

Song makeSong(String id) => Song(
  id: id,
  coverId: '',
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
    registerFallbackValue(makeSong('fallback'));
  });

  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockSongDownloader downloader;
  late MockCoverRepository cover;

  setUp(() {
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    downloader = MockSongDownloader();
    cover = MockCoverRepository();

    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
  });

  Future<void> pumpItem(
    WidgetTester tester,
    Song song, {
    required bool webDownload,
  }) {
    return tester.pumpWidget(
      MultiProvider(
        providers: [
          // the repositories that notify their listeners have to be provided
          // through their notifier provider
          ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
          Provider<PlaybackManager>.value(value: playback),
          ChangeNotifierProvider<SongDownloader>.value(value: downloader),
          Provider<CoverRepository>.value(value: cover),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SongListItem(
              song: song,
              showPlaybackStatus: false,
              webDownload: webDownload,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
  }

  testWidgets('web shows Download and never Remove download', (tester) async {
    final song = makeSong('s1');
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.downloaded);
    await pumpItem(tester, song, webDownload: true);
    await openMenu(tester);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Remove download'), findsNothing);
  });

  testWidgets('web Download saves the file instead of touching the offline '
      'library', (tester) async {
    final song = makeSong('s1');
    when(() => downloader.saveToDisk(any()))
        .thenAnswer((_) async => const Result.ok(null));
    await pumpItem(tester, song, webDownload: true);
    await openMenu(tester);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    verify(() => downloader.saveToDisk(song)).called(1);
    verifyNever(() => downloader.toggleDownload(any()));
    expect(find.text("Saving 'Song s1'"), findsOneWidget);
  });

  testWidgets('native keeps the offline download entry', (tester) async {
    final song = makeSong('s1');
    when(() => downloader.toggleDownload(any()))
        .thenAnswer((_) async => const Result.ok(null));
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Remove download'), findsNothing);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    verify(() => downloader.toggleDownload(song)).called(1);
  });

  testWidgets('native shows the offline toggle and Save to Downloads together', (
    tester,
  ) async {
    final song = makeSong('s1');
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Save to Downloads…'), findsOneWidget);
  });

  testWidgets('Save to Downloads saves through the downloader and toasts the saved file', (
    tester,
  ) async {
    final song = makeSong('s1');
    when(() => downloader.downloadToFile(any()))
        .thenAnswer(
          (_) async => const Result<String>.ok(
            '/home/mai/Music/Artist - Song s1.mp3',
          ),
        );
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    await tester.tap(find.text('Save to Downloads…'));
    await tester.pumpAndSettle();
    verify(() => downloader.downloadToFile(song)).called(1);
    verifyNever(() => downloader.toggleDownload(any()));
    expect(find.text('Saved to Downloads'), findsOneWidget);
  });

  testWidgets('a cancelled save dialog is a clean no-op', (tester) async {
    final song = makeSong('s1');
    when(() => downloader.downloadToFile(any()))
        .thenAnswer((_) async => const Result<String>.error(CanceledException()));
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    await tester.tap(find.text('Save to Downloads…'));
    await tester.pumpAndSettle();
    // no toast claiming success, no error toast for a closed dialog
    expect(find.text('Saved to Downloads'), findsNothing);
    expect(find.text('An unexpected error occurred'), findsNothing);
  });

  testWidgets('a failed save shows the real failure text', (tester) async {
    final song = makeSong('s1');
    when(() => downloader.downloadToFile(any()))
        .thenAnswer(
          (_) async => const Result<String>.error(
            AppException("Can't download 'Song s1': metadata unavailable"),
          ),
        );
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    await tester.tap(find.text('Save to Downloads…'));
    await tester.pumpAndSettle();
    expect(
      find.text("Can't download 'Song s1': metadata unavailable"),
      findsOneWidget,
    );
    expect(find.text('Saved to Downloads'), findsNothing);
  });

  testWidgets('native offers Remove download for a downloaded song', (
    tester,
  ) async {
    final song = makeSong('s1');
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.downloaded);
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    expect(find.text('Remove download'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
  });
}
