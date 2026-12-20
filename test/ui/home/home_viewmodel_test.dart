import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock
    with ChangeNotifier
    implements AuthRepository {}

class MockHomeLayoutSettings extends Mock implements HomeLayoutSettings {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockSyncViewModel extends Mock implements SyncViewModel {}

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockSongDownloader extends Mock implements SongDownloader {}

void main() {
  late MockHomeLayoutSettings settings;
  late MockSubsonicRepository subsonic;
  late MockMusicFoldersRepository musicFolders;
  late MockServerSupport supports;
  late MockLocalLibrarySource library;
  late MockSongDownloader downloader;
  late StreamController<void> debouncedController;

  setUp(() {
    settings = MockHomeLayoutSettings();
    subsonic = MockSubsonicRepository();
    musicFolders = MockMusicFoldersRepository();
    supports = MockServerSupport();
    library = MockLocalLibrarySource();
    downloader = MockSongDownloader();
    debouncedController = StreamController<void>.broadcast();

    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => settings.selectedOptions)
        .thenReturn([HomeContentOption.randomSongs]);
    when(() => musicFolders.debounced)
        .thenAnswer((_) => debouncedController.stream);
    when(() => library.folder).thenReturn(null);
    when(() => library.scanning).thenReturn(false);
    when(() => library.hasFolder).thenReturn(false);
    when(() => library.folderDisplay).thenReturn('Not set');
    when(() => downloader.retryFailedDownloads()).thenAnswer((_) async => 0);
  });

  tearDown(() async {
    await debouncedController.close();
  });

  HomeViewModel buildViewModel() => HomeViewModel(
    settings: settings,
    subsonicRepository: subsonic,
    musicFolders: musicFolders,
    localLibrary: library,
    downloader: downloader,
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

  group('refreshAll', () {
    test(
      'one pull refreshes the sections, the local folder and downloads',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.folder).thenReturn('/music');
        when(() => library.scan())
            .thenAnswer((_) async => const ScanReport(indexed: 2, removed: 1));
        when(() => downloader.retryFailedDownloads())
            .thenAnswer((_) async => 3);
        final vm = buildViewModel();

        final emitted = <bool>[];
        final sub = vm.refreshStream.listen(emitted.add);

        final report = await vm.refreshAll();

        expect(emitted, [true], reason: 'the server sections get the event');
        verify(() => library.scan()).called(1);
        verify(() => downloader.retryFailedDownloads()).called(1);
        expect(report.sections, 0);
        expect(report.local?.indexed, 2);
        expect(report.local?.removed, 1);
        expect(report.retried, 3);
        expect(vm.lastRefreshReport, same(report));
        expect(vm.refreshing, isFalse);
        await sub.cancel();
        vm.dispose();
      },
    );

    test('a pull without a folder does not scan', () async {
      when(() => supports.randomSeed).thenReturn(false);
      when(() => library.folder).thenReturn(null);
      final vm = buildViewModel();

      final report = await vm.refreshAll();

      verifyNever(() => library.scan());
      expect(report.local, isNull);
      vm.dispose();
    });

    test('two pulls at once run the work once and both settle', () async {
      when(() => supports.randomSeed).thenReturn(false);
      when(() => library.folder).thenReturn('/music');
      final gate = Completer<ScanReport>();
      when(() => library.scan()).thenAnswer((_) => gate.future);
      final vm = buildViewModel();

      final first = vm.refreshAll();
      final second = vm.refreshAll();
      expect(vm.refreshing, isTrue);

      gate.complete(const ScanReport(indexed: 5));
      await Future.wait([first, second]);

      verify(() => library.scan()).called(1);
      verify(() => downloader.retryFailedDownloads()).called(1);
      expect(vm.refreshing, isFalse);
      vm.dispose();
    });
  });

  group('refresh waits for the sections', () {
    test('refresh completes only after the triggered section load', () async {
      when(() => supports.randomSeed).thenReturn(false);
      final vm = buildViewModel();

      final gate = Completer<void>();
      final sub = vm.refreshStream.listen((_) {
        vm.trackSectionRefresh(gate.future);
      });

      final refresh = vm.refresh(true);
      var done = false;
      unawaited(refresh.then((_) => done = true));
      await Future<void>.delayed(Duration.zero);

      expect(done, isFalse, reason: 'the section load is still running');

      gate.complete();
      final settled = await refresh;
      expect(done, isTrue);
      expect(settled, 1);
      await sub.cancel();
      vm.dispose();
    });
  });

  group('resume', () {
    test('a resume with no folder change does not reload the home', () async {
      when(() => supports.randomSeed).thenReturn(false);
      when(() => library.scanIfChanged()).thenAnswer((_) async => false);
      final vm = buildViewModel();

      final emitted = <bool>[];
      final sub = vm.refreshStream.listen(emitted.add);

      await vm.onResumed();
      await Future<void>.delayed(Duration.zero);

      verify(() => library.scanIfChanged()).called(1);
      expect(emitted, isEmpty, reason: 'no change: no scan and no reload');
      await sub.cancel();
      vm.dispose();
    });

    test(
      'a resume whose folder changed rescans and reloads the home',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.scanIfChanged()).thenAnswer((_) async => true);
        final vm = buildViewModel();

        final emitted = <bool>[];
        final sub = vm.refreshStream.listen(emitted.add);

        await vm.onResumed();
        await Future<void>.delayed(Duration.zero);

        expect(emitted, [false]);
        await sub.cancel();
        vm.dispose();
      },
    );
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

    test('a refresh after dispose does not add to the closed stream', () async {
      when(() => supports.randomSeed).thenReturn(true);
      final vm = buildViewModel();
      vm.dispose();

      final settled = await vm.refresh(true);

      expect(settled, 0);
    });
  });

  group('server switch and local controls', () {
    test(
      'switching active server notifies and triggers a Home refresh',
      () async {
        final auth = MockAuthRepository();
        var activeId = 'srv1';
        when(() => auth.activeServerId).thenAnswer((_) => activeId);

        final vm = HomeViewModel(
          settings: settings,
          subsonicRepository: subsonic,
          musicFolders: musicFolders,
          localLibrary: library,
          downloader: downloader,
          authRepository: auth,
        );
        expect(vm.isLocalActive, isFalse);

        final emitted = <bool>[];
        final sub = vm.refreshStream.listen(emitted.add);
        var notified = 0;
        vm.addListener(() => notified++);

        activeId = AuthRepository.localServerId;
        auth.notifyListeners();
        await Future<void>.delayed(Duration.zero);

        expect(vm.isLocalActive, isTrue);
        expect(notified, greaterThanOrEqualTo(1));
        expect(emitted, [false]);
        await sub.cancel();
        vm.dispose();
      },
    );

    test('pickLocalFolder and rescanLocalFolder delegate to LocalLibrarySource', () async {
      when(() => library.hasFolder).thenReturn(true);
      when(() => library.pickFolder())
          .thenAnswer((_) async => const Result.ok(true));
      when(() => library.scan()).thenAnswer((_) async => const ScanReport());

      final vm = buildViewModel();

      final picked = await vm.pickLocalFolder();
      expect(picked, const Result.ok(true));
      verify(() => library.pickFolder()).called(1);

      await vm.rescanLocalFolder();
      verify(() => library.scan()).called(1);
      vm.dispose();
    });
  });
}
