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

  group('dispose', () {
    test('removes the downloader listener', () {
      final vm = buildViewModel();

      vm.dispose();

      verify(() => downloader.removeListener(any())).called(1);
    });
  });
}
