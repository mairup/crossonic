import 'dart:async';

import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockHomeLayoutSettings extends Mock implements HomeLayoutSettings {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockSyncViewModel extends Mock implements SyncViewModel {}

void main() {
  late MockHomeLayoutSettings settings;
  late MockSubsonicRepository subsonic;
  late MockMusicFoldersRepository musicFolders;
  late MockServerSupport supports;
  late MockSyncViewModel sync;
  late StreamController<void> debouncedController;

  setUp(() {
    settings = MockHomeLayoutSettings();
    subsonic = MockSubsonicRepository();
    musicFolders = MockMusicFoldersRepository();
    supports = MockServerSupport();
    sync = MockSyncViewModel();
    debouncedController = StreamController<void>.broadcast();

    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => settings.selectedOptions)
        .thenReturn([HomeContentOption.randomSongs]);
    when(() => musicFolders.debounced)
        .thenAnswer((_) => debouncedController.stream);
    when(() => sync.localSyncSupported).thenReturn(true);
    when(() => sync.syncFolderIsDefault).thenReturn(true);
  });

  tearDown(() async {
    await debouncedController.close();
  });

  HomeViewModel buildViewModel() => HomeViewModel(
    settings: settings,
    subsonicRepository: subsonic,
    musicFolders: musicFolders,
    sync: sync,
  );

  group('constructor', () {
    test('sets seed when randomSeed is supported', () {
      when(() => supports.randomSeed).thenReturn(true);
      final vm = buildViewModel();
      expect(vm.seed, isNotNull);
      vm.dispose();
    });

    test('seed is null when randomSeed is not supported', () {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();
      expect(vm.seed, isNull);
      vm.dispose();
    });

    test('content is populated from settings on construction', () {
      when(() => supports.randomSeed).thenReturn(false);
      when(() => settings.selectedOptions).thenReturn([
        HomeContentOption.randomSongs,
        HomeContentOption.favoriteArtists,
      ]);
      final vm = buildViewModel();
      expect(vm.content, [
        HomeContentOption.randomSongs,
        HomeContentOption.favoriteArtists,
      ]);
      vm.dispose();
    });
  });

  group('settings change', () {
    test('updates content and notifies listeners when settings change', () {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();

      final seen = <List<HomeContentOption>>[];
      vm.addListener(() => seen.add(List.of(vm.content)));

      final listener =
          verify(() => settings.addListener(captureAny())).captured.single
              as void Function();

      when(() => settings.selectedOptions)
          .thenReturn([HomeContentOption.favoriteArtists]);
      listener();

      expect(seen, isNotEmpty);
      expect(vm.content, [HomeContentOption.favoriteArtists]);
      vm.dispose();
    });
  });

  group('refresh', () {
    test(
      'refresh(true) regenerates seed when randomSeed supported and notifies',
      () async {
        when(() => supports.randomSeed).thenReturn(true);
        final vm = buildViewModel();
        final seedBefore = vm.seed;

        final notifications = <String?>[];
        vm.addListener(() => notifications.add(vm.seed));

        vm.refresh(true);

        expect(vm.seed, isNotNull);
        expect(vm.seed, isNot(seedBefore));
        expect(notifications, [vm.seed]);
        vm.dispose();
      },
    );

    test('refresh(true) does not touch seed or notify when randomSeed unsupported but still emits true', () async {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();

      final notifications = <String?>[];
      vm.addListener(() => notifications.add(vm.seed));

      final emitted = <bool>[];
      final sub = vm.refreshStream.listen(emitted.add);

      vm.refresh(true);
      await Future.delayed(Duration.zero);

      expect(vm.seed, isNull);
      expect(notifications, isEmpty);
      expect(emitted, [true]);
      await sub.cancel();
      vm.dispose();
    });

    test('refresh(true) emits true on refreshStream', () async {
      when(() => supports.randomSeed).thenReturn(true);
      final vm = buildViewModel();

      final emitted = <bool>[];
      final sub = vm.refreshStream.listen(emitted.add);

      vm.refresh(true);
      await Future.delayed(Duration.zero);

      expect(emitted, [true]);
      await sub.cancel();
      vm.dispose();
    });

    test('refresh(false) does NOT change seed', () async {
      when(() => supports.randomSeed).thenReturn(true);
      final vm = buildViewModel();
      final seedBefore = vm.seed;

      vm.refresh(false);

      expect(vm.seed, seedBefore);
      vm.dispose();
    });

    test('refresh(false) emits false on refreshStream', () async {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();

      final emitted = <bool>[];
      final sub = vm.refreshStream.listen(emitted.add);

      vm.refresh(false);
      await Future.delayed(Duration.zero);

      expect(emitted, [false]);
      await sub.cancel();
      vm.dispose();
    });
  });

  group('folderConfigured', () {
    test('a fresh install (no custom folder) is not configured', () {
      when(() => sync.localSyncSupported).thenReturn(true);
      when(() => sync.syncFolderIsDefault).thenReturn(true);
      final vm = buildViewModel();
      expect(vm.folderConfigured, isFalse);
      vm.dispose();
    });

    test('a picked custom folder is configured', () {
      when(() => sync.localSyncSupported).thenReturn(true);
      when(() => sync.syncFolderIsDefault).thenReturn(false);
      final vm = buildViewModel();
      expect(vm.folderConfigured, isTrue);
      vm.dispose();
    });

    test('a platform without local folders is not configured', () {
      when(() => sync.localSyncSupported).thenReturn(false);
      when(() => sync.syncFolderIsDefault).thenReturn(false);
      final vm = buildViewModel();
      expect(vm.folderConfigured, isFalse);
      vm.dispose();
    });

    test('a sync viewmodel change notifies home subscribers', () {
      when(() => sync.localSyncSupported).thenReturn(true);
      when(() => sync.syncFolderIsDefault).thenReturn(true);
      final vm = buildViewModel();

      final notifications = <bool>[];
      vm.addListener(() => notifications.add(vm.folderConfigured));

      when(() => sync.syncFolderIsDefault).thenReturn(false);
      final listener =
          verify(() => sync.addListener(captureAny())).captured.single
              as void Function();
      listener();

      expect(notifications, [true]);
      vm.dispose();
    });
  });

  group('music folder debounce', () {
    test('debounced music folder event triggers refresh(false)', () async {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();

      final emitted = <bool>[];
      final sub = vm.refreshStream.listen(emitted.add);

      debouncedController.add(null);
      await Future.delayed(Duration.zero);

      expect(emitted, [false]);
      await sub.cancel();
      vm.dispose();
    });
  });

  group('dispose', () {
    test('dispose closes refreshStream', () async {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();

      bool streamClosed = false;
      final sub = vm.refreshStream.listen(
        null,
        onDone: () => streamClosed = true,
      );

      vm.dispose();
      await Future.delayed(Duration.zero);

      expect(streamClosed, isTrue);
      await sub.cancel();
    });

    test('dispose removes settings listener', () {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();

      vm.dispose();

      verify(() => settings.removeListener(any())).called(1);
    });
  });
}
