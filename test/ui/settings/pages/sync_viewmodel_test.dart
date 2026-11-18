/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/
 */

import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSongDownloader extends Mock implements SongDownloader {}

/// The settings page reads the sync quality through [SyncViewModel], which must
/// stay in step with [SongDownloader] in both directions: the page shows what
/// the downloader will act on, and a change made in the page reaches the
/// downloader that builds the download URLs.
void main() {
  late MockSongDownloader downloader;

  // mocktail needs a valid SyncQuality to build the `any()` matcher
  setUpAll(() => registerFallbackValue(SyncQuality.best));

  setUp(() {
    downloader = MockSongDownloader();
    when(() => downloader.syncQuality).thenReturn(SyncQuality.best);
    when(() => downloader.downloadFavorites).thenReturn(false);
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.setSyncQuality(any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => downloader.setFavoritesDownload(any()))
        .thenAnswer((_) async => const Result.ok(null));
    // the view model refreshes the progress on every notification, so the
    // mock must answer that call like the real downloader does
    when(
      () => downloader.syncProgress(),
    ).thenAnswer((_) async => const SyncProgress());
  });

  SyncViewModel buildViewModel() => SyncViewModel(downloader: downloader);

  group('constructor', () {
    test('reads the quality the downloader currently uses', () {
      when(() => downloader.syncQuality).thenReturn(SyncQuality.compressed);

      final vm = buildViewModel();

      expect(vm.syncQuality, SyncQuality.compressed);
      vm.dispose();
    });

    test('reports the platform gate from the downloader', () {
      when(() => downloader.localSyncSupported).thenReturn(false);

      final vm = buildViewModel();

      expect(vm.localSyncSupported, isFalse);
      vm.dispose();
    });

    test('reads the favorites setting the downloader currently keeps', () {
      when(() => downloader.downloadFavorites).thenReturn(true);

      final vm = buildViewModel();

      expect(vm.favoritesDownload, isTrue);
      vm.dispose();
    });
  });

  group('updateQuality', () {
    test('writes through to the downloader', () {
      final vm = buildViewModel();

      vm.updateQuality(SyncQuality.compressed);

      verify(() => downloader.setSyncQuality(SyncQuality.compressed)).called(1);
      vm.dispose();
    });

    test('reports the result the setting write produced', () async {
      when(() => downloader.setSyncQuality(any()))
          .thenAnswer(
            (_) async => const Result.error(AppException("Setting not saved")),
          );

      final vm = buildViewModel();

      final result = await vm.updateQuality(SyncQuality.best);

      expect(result, isA<Err>());
      vm.dispose();
    });
  });

  group('setFavoritesDownload', () {
    test('writes through to the downloader', () {
      final vm = buildViewModel();

      vm.setFavoritesDownload(true);

      verify(() => downloader.setFavoritesDownload(true)).called(1);
      vm.dispose();
    });

    test('reports the result the setting write produced', () async {
      when(() => downloader.setFavoritesDownload(any())).thenAnswer(
        (_) async => const Result.error(AppException("Setting not saved")),
      );

      final vm = buildViewModel();

      final result = await vm.setFavoritesDownload(true);

      expect(result, isA<Err>());
      vm.dispose();
    });
  });

  group('downloader notification', () {
    test('re-reads and notifies when the quality changes', () {
      final vm = buildViewModel();
      final listener =
          verify(
                () => downloader.addListener(captureAny()),
              ).captured.single
              as void Function();

      var notified = false;
      vm.addListener(() => notified = true);
      when(() => downloader.syncQuality).thenReturn(SyncQuality.compressed);
      listener();

      expect(vm.syncQuality, SyncQuality.compressed);
      expect(notified, isTrue);
      vm.dispose();
    });

    test('an unchanged quality notifies nothing', () {
      final vm = buildViewModel();
      final listener =
          verify(
                () => downloader.addListener(captureAny()),
              ).captured.single
              as void Function();

      var notified = false;
      vm.addListener(() => notified = true);
      listener();

      expect(notified, isFalse);
      vm.dispose();
    });

    test('re-reads and notifies when the favorites setting changes', () {
      final vm = buildViewModel();
      final listener =
          verify(
                () => downloader.addListener(captureAny()),
              ).captured.single
              as void Function();

      var notified = false;
      vm.addListener(() => notified = true);
      when(() => downloader.downloadFavorites).thenReturn(true);
      listener();

      expect(vm.favoritesDownload, isTrue);
      expect(notified, isTrue);
      vm.dispose();
    });
  });

  group('progress and status', () {
    Future<SyncViewModel> buildWith(SyncProgress progress) async {
      when(() => downloader.syncProgress()).thenAnswer((_) async => progress);
      final vm = buildViewModel();
      // the view model reads the progress asynchronously; give it the turn
      await Future<void>.delayed(Duration.zero);
      return vm;
    }

    test('an empty library shows no status', () async {
      final vm = await buildWith(const SyncProgress());

      expect(vm.status, SyncStatus.hidden);
      vm.dispose();
    });

    test('a song in flight is syncing and names the target', () async {
      final vm = await buildWith(
        const SyncProgress(
          total: 47,
          downloaded: 12,
          downloading: 1,
          target: (title: 'Childhood', artist: 'Radiohead'),
        ),
      );

      expect(vm.status, SyncStatus.syncing);
      expect(vm.progress.target!.title, 'Childhood');
      vm.dispose();
    });

    test('a queued task that can run is syncing', () async {
      final vm = await buildWith(
        const SyncProgress(total: 10, queued: 3),
      );

      expect(vm.status, SyncStatus.syncing);
      vm.dispose();
    });

    test('every queued task paused shows paused', () async {
      final vm = await buildWith(
        const SyncProgress(total: 10, queued: 3, paused: 3),
      );

      expect(vm.status, SyncStatus.paused);
      vm.dispose();
    });

    test('missing songs with nothing queued show paused', () async {
      final vm = await buildWith(const SyncProgress(total: 10, downloaded: 4));

      expect(vm.status, SyncStatus.paused);
      vm.dispose();
    });

    test('a full library shows complete', () async {
      final vm = await buildWith(const SyncProgress(total: 10, downloaded: 10));

      expect(vm.status, SyncStatus.complete);
      vm.dispose();
    });

    test('a progress change re-reads and notifies', () async {
      final vm = buildViewModel();
      final listener =
          verify(
                () => downloader.addListener(captureAny()),
              ).captured.single
              as void Function();

      var notified = false;
      vm.addListener(() => notified = true);
      when(
        () => downloader.syncProgress(),
      ).thenAnswer(
        (_) async => const SyncProgress(total: 5, downloaded: 2, queued: 3),
      );
      listener();
      await Future<void>.delayed(Duration.zero);

      expect(vm.progress.total, 5);
      expect(vm.progress.downloaded, 2);
      expect(notified, isTrue);
      vm.dispose();
    });

    test('an unchanged progress notifies nothing', () async {
      final vm = buildViewModel();
      final listener =
          verify(
                () => downloader.addListener(captureAny()),
              ).captured.single
              as void Function();

      var notified = false;
      vm.addListener(() => notified = true);
      listener();
      await Future<void>.delayed(Duration.zero);

      expect(notified, isFalse);
      vm.dispose();
    });
  });

  group('dispose', () {
    test('removes the downloader listener', () {
      final vm = buildViewModel();

      vm.dispose();

      verify(() => downloader.removeListener(any())).called(1);
    });
  });
}
