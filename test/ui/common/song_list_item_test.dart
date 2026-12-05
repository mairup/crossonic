/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/common/song_list_item.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

Song makeSong(String id, {String? contentType}) => Song(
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
  contentType: contentType,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
);

void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(makeSong('fallback'));
    registerFallbackValue(downloadChoices(makeSong('fallback')).first);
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
    // CoverArt reads the cover generation on every build; an
    // unstubbed mock would return null and break the provider.
    when(() => cover.coverGeneration(any())).thenReturn(0);

    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    // the sync entry is native-only; pumpItem narrows this per row
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
  });

  Future<void> pumpItem(
    WidgetTester tester,
    Song song, {
    required bool webDownload,
  }) {
    // a browser keeps no offline library, so its rows offer no sync entry
    when(() => downloader.localSyncSupported).thenReturn(!webDownload);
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

  void setSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
  }

  /// Runs [body] as a desktop build. The override has to be cleared inside the
  /// test body: the binding's invariant check runs before tearDown.
  Future<void> onDesktop(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  /// Stubs the one transfer a save goes through (one format on offer or the
  /// user's pick, both end up in saveWithChoice).
  void stubSave([Result<String> result = const Result<String>.ok('')]) {
    when(
      () => downloader.saveWithChoice(
        any(),
        any(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).thenAnswer((_) async => result);
  }

  /// The (song, choice) pairs the stubbed transfer saw.
  List<dynamic> savedCalls() => verify(
    () => downloader.saveWithChoice(
      captureAny(),
      captureAny(),
      onProgress: any(named: 'onProgress'),
      cancellation: any(named: 'cancellation'),
    ),
  ).captured;

  void verifyNoSave() => verifyNever(
    () => downloader.saveWithChoice(
      any(),
      any(),
      onProgress: any(named: 'onProgress'),
      cancellation: any(named: 'cancellation'),
    ),
  );

  testWidgets('web shows Download and never Remove download', (tester) async {
    final song = makeSong('s1');
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.downloaded);
    await pumpItem(tester, song, webDownload: true);
    await openMenu(tester);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Remove download'), findsNothing);
  });

  testWidgets('a native row offers the sync entry, a browser row does not', (
    tester,
  ) async {
    // native: the downloader owns the offline library, so the entry is there
    await pumpItem(tester, makeSong('s1'), webDownload: false);
    await openMenu(tester);
    expect(find.text('Sync'), findsOneWidget);
    expect(find.text('Synced'), findsNothing);

    // browser: no offline library, so the entry is absent while the single
    // Download stays. The gate reads the downloader, which reports no support
    // on the browser (the row's webDownload flag only mirrors that platform).
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await pumpItem(tester, makeSong('s1'), webDownload: true);
    await openMenu(tester);
    expect(find.text('Sync'), findsNothing);
    expect(find.text('Synced'), findsNothing);
    expect(find.text('Download'), findsOneWidget);
  });

  testWidgets('web Download saves the file instead of touching the offline '
      'library', (tester) async {
    final song = makeSong('s1');
    stubSave();
    await pumpItem(tester, song, webDownload: true);
    await openMenu(tester);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    final captured = savedCalls();
    expect((captured[0] as Song).id, 's1');
    expect((captured[1] as DownloadChoice).label, 'MP3');
    verifyNever(() => downloader.toggleDownload(any()));
    expect(find.text('Saved MP3'), findsOneWidget);
  });

  testWidgets('mobile offers a single Download that saves a file', (
    tester,
  ) async {
    final song = makeSong('s1');
    stubSave(const Result<String>.ok('/storage/emulated/0/Download/song.mp3'));
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Save to Downloads…'), findsNothing);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(savedCalls().length, 2);
    verifyNever(() => downloader.toggleDownload(any()));
    expect(find.text('Saved MP3'), findsOneWidget);
  });

  testWidgets('a single-choice save shows the transfer until it finishes', (
    tester,
  ) async {
    final song = makeSong('s1');
    final pending = Completer<Result<String>>();
    when(
      () => downloader.saveWithChoice(
        any(),
        any(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).thenAnswer((_) => pending.future);
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    await tester.tap(find.text('Download'));
    // the bytes are still on their way: the card reports it and offers Cancel
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Saved MP3'), findsNothing);

    pending.complete(const Result<String>.ok('/saved/song.mp3'));
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Saved MP3'), findsOneWidget);
  });

  testWidgets('mobile offers no offline entry, not even for a downloaded song', (
    tester,
  ) async {
    final song = makeSong('s1');
    when(() => downloader.getStatus(any()))
        .thenReturn(DownloadStatus.downloaded);
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Remove download'), findsNothing);
  });

  testWidgets('a FLAC row on mobile opens the chooser from Download', (
    tester,
  ) async {
    final song = makeSong('s1', contentType: 'audio/flac');
    await pumpItem(tester, song, webDownload: false);
    await openMenu(tester);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(find.text('FLAC'), findsOneWidget);
    expect(find.text('MP3'), findsOneWidget);
    verifyNoSave();
  });

  testWidgets('desktop Download saves a file instead of touching the offline '
      'library', (tester) async {
    await onDesktop(() async {
      final song = makeSong('s1');
      stubSave(const Result<String>.ok('/home/mai/Music/song.mp3'));
      await pumpItem(tester, song, webDownload: false);
      await openMenu(tester);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(savedCalls().length, 2);
      verifyNever(() => downloader.toggleDownload(any()));
      expect(find.text('Saved MP3'), findsOneWidget);
    });
  });

  testWidgets('desktop offers one Download and no offline toggle', (
    tester,
  ) async {
    await onDesktop(() async {
      final song = makeSong('s1');
      await pumpItem(tester, song, webDownload: false);
      await openMenu(tester);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Save to Downloads…'), findsNothing);
      expect(find.text('Remove download'), findsNothing);
    });
  });

  testWidgets('a download saves through the downloader and toasts the saved file', (
    tester,
  ) async {
    await onDesktop(() async {
      final song = makeSong('s1');
      stubSave(const Result<String>.ok('/home/mai/Music/Artist - Song s1.mp3'));
      await pumpItem(tester, song, webDownload: false);
      await openMenu(tester);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(savedCalls().length, 2);
      verifyNever(() => downloader.toggleDownload(any()));
      expect(find.text('Saved MP3'), findsOneWidget);
    });
  });

  testWidgets('a cancelled save dialog is a clean no-op', (tester) async {
    await onDesktop(() async {
      final song = makeSong('s1');
      stubSave(const Result<String>.error(CanceledException()));
      await pumpItem(tester, song, webDownload: false);
      await openMenu(tester);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      // no toast claiming success, no error toast for a closed dialog
      expect(find.text('Saved MP3'), findsNothing);
      expect(find.text('An unexpected error occurred'), findsNothing);
      // the card is gone rather than left asking about a cancelled transfer
      expect(find.text('Cancel'), findsNothing);
    });
  });

  testWidgets('a failed save shows the real failure text', (tester) async {
    await onDesktop(() async {
      final song = makeSong('s1');
      stubSave(
        const Result<String>.error(
          AppException("Can't download 'Song s1': metadata unavailable"),
        ),
      );
      await pumpItem(tester, song, webDownload: false);
      await openMenu(tester);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(
        find.text("Can't download 'Song s1': metadata unavailable"),
        findsOneWidget,
      );
      expect(find.text('Saved MP3'), findsNothing);
      // the card is the error surface now: it offers the retry
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(
        find.text("Can't download 'Song s1': metadata unavailable"),
        findsNothing,
      );
    });
  });

  testWidgets('a downloaded song still offers the one Download on desktop', (
    tester,
  ) async {
    await onDesktop(() async {
      final song = makeSong('s1');
      when(() => downloader.getStatus(any()))
          .thenReturn(DownloadStatus.downloaded);
      await pumpItem(tester, song, webDownload: false);
      await openMenu(tester);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Remove download'), findsNothing);
    });
  });

  testWidgets('a FLAC row on web opens the chooser instead of saving directly', (
    tester,
  ) async {
    final song = makeSong('s1', contentType: 'audio/flac');
    await pumpItem(tester, song, webDownload: true);
    await openMenu(tester);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(find.text('FLAC'), findsOneWidget);
    expect(find.text('MP3'), findsOneWidget);
    verifyNoSave();
  });

  testWidgets('mp3 and unknown rows save immediately with no chooser (web and '
      'native)', (tester) async {
    stubSave(const Result<String>.ok('/tmp/song.mp3'));
    for (final contentType in [null, 'audio/mpeg']) {
      final song = makeSong(contentType ?? 'nonnull', contentType: contentType);
      await pumpItem(tester, song, webDownload: true);
      await openMenu(tester);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(find.text('FLAC'), findsNothing);
      final saved = savedCalls()[0] as Song;
      expect(saved.contentType, song.contentType);
      clearInteractions(downloader);

      await pumpItem(tester, song, webDownload: false);
      await openMenu(tester);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(find.text('FLAC'), findsNothing);
      final savedNative = savedCalls()[0] as Song;
      expect(savedNative.contentType, song.contentType);
      clearInteractions(downloader);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('choosing MP3 in a FLAC row saves through saveWithChoice', (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final song = makeSong('s1', contentType: 'audio/flac');
    final mp3 = downloadChoices(song).last;
    when(
      () => downloader.saveWithChoice(
        any(),
        any(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).thenAnswer((_) async => const Result<String>.ok(''));
    await pumpItem(tester, song, webDownload: true);
    await openMenu(tester);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MP3'));
    await tester.pumpAndSettle();
    final captured = verify(
      () => downloader.saveWithChoice(
        captureAny(),
        captureAny(),
        onProgress: any(named: 'onProgress'),
        cancellation: any(named: 'cancellation'),
      ),
    ).captured;
    expect((captured[0] as Song).contentType, 'audio/flac');
    expect((captured[1] as DownloadChoice).label, mp3.label);
    expect((captured[1] as DownloadChoice).params, mp3.params);
    expect(find.text('Saved MP3'), findsOneWidget);
  });
}
