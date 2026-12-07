import 'dart:async';

import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/home/components/data_source.dart';
import 'package:crossonic/ui/home/components/song_list_viewmodel.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockHomeLayoutSettings extends Mock implements HomeLayoutSettings {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMultiSourceLibrary extends Mock implements MultiSourceLibrary {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockSyncViewModel extends Mock implements SyncViewModel {}

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockSongDownloader extends Mock implements SongDownloader {}

void main() {
  late MockHomeLayoutSettings settings;
  late MockSubsonicRepository subsonic;
  late MockMultiSourceLibrary multiSource;
  late MockMusicFoldersRepository musicFolders;
  late MockServerSupport supports;
  late MockSyncViewModel sync;
  late MockLocalLibrarySource library;
  late MockSongDownloader downloader;
  late StreamController<void> debouncedController;

  setUp(() {
    settings = MockHomeLayoutSettings();
    subsonic = MockSubsonicRepository();
    multiSource = MockMultiSourceLibrary();
    musicFolders = MockMusicFoldersRepository();
    supports = MockServerSupport();
    sync = MockSyncViewModel();
    library = MockLocalLibrarySource();
    downloader = MockSongDownloader();
    debouncedController = StreamController<void>.broadcast();

    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => settings.selectedOptions)
        .thenReturn([HomeContentOption.randomSongs]);
    when(() => musicFolders.debounced)
        .thenAnswer((_) => debouncedController.stream);
    when(() => sync.localSyncSupported).thenReturn(true);
    when(() => sync.syncFolderIsDefault).thenReturn(true);
    when(() => library.folder).thenReturn(null);
    // a populated index by default: the cold-start gate skips the scan and
    // the existing refresh/resume behaviour stays pinned; the cold-start
    // group below overrides this where it matters
    when(() => library.hasIndexedSongs).thenReturn(true);
    when(() => downloader.retryFailedDownloads()).thenAnswer((_) async => 0);
    when(() => subsonic.rescanServers()).thenAnswer((_) async => 0);
  });

  tearDown(() async {
    await debouncedController.close();
  });

  HomeViewModel buildViewModel() => HomeViewModel(
    settings: settings,
    subsonicRepository: subsonic,
    multiSourceLibrary: multiSource,
    musicFolders: musicFolders,
    sync: sync,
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

    test(
      'the first-run folder card shows only where a folder can be picked',
      () {
        // web has no local library: localSyncSupported is false there, and the
        // card must not sit at the top of home forever
        when(() => sync.localSyncSupported).thenReturn(false);
        when(() => sync.syncFolderIsDefault).thenReturn(true);
        final web = buildViewModel();
        expect(web.showFirstRunFolderCard, isFalse);
        web.dispose();

        when(() => sync.localSyncSupported).thenReturn(true);
        when(() => sync.syncFolderIsDefault).thenReturn(true);
        final fresh = buildViewModel();
        expect(fresh.showFirstRunFolderCard, isTrue);
        fresh.dispose();

        when(() => sync.syncFolderIsDefault).thenReturn(false);
        final picked = buildViewModel();
        expect(picked.showFirstRunFolderCard, isFalse);
        picked.dispose();
      },
    );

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
        when(() => subsonic.rescanServers()).thenAnswer((_) async => 2);
        final vm = buildViewModel();

        final emitted = <bool>[];
        final sub = vm.refreshStream.listen(emitted.add);

        final report = await vm.refreshAll();

        expect(emitted, [true], reason: 'the server sections get the event');
        verify(() => library.scan()).called(1);
        verify(() => subsonic.rescanServers()).called(1);
        verify(() => downloader.retryFailedDownloads()).called(1);
        expect(report.sections, 0);
        expect(report.local?.indexed, 2);
        expect(report.local?.removed, 1);
        expect(report.servers, 2);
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

    test(
      'a pull retries every source: it clears the cached unreachable verdicts',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        final vm = buildViewModel();

        await vm.refreshAll();

        verify(() => multiSource.clearUnreachableVerdicts()).called(1);
        vm.dispose();
      },
    );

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

    test(
      'a pull reaches the servers: an addition the mock scan commits is '
      'visible to the section reload the gesture triggers',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        // the fake server index gains the album when the rescan is started
        final serverIndex = <String>[];
        when(() => subsonic.rescanServers()).thenAnswer((_) async {
          serverIndex.add('New Album');
          return 1;
        });
        final vm = buildViewModel();

        final seenBySection = <List<String>>[];
        final sub = vm.refreshStream.listen((_) {
          seenBySection.add(List.of(serverIndex));
          vm.trackSectionRefresh(Future.value());
        });

        final report = await vm.refreshAll();
        await Future<void>.delayed(Duration.zero);

        expect(report.servers, 1);
        expect(
          seenBySection,
          [
            ['New Album'],
          ],
          reason:
              'the section reload the pull triggered sees the server addition',
        );
        await sub.cancel();
        vm.dispose();
      },
    );

    test(
      'a pull shows what its own scan committed in the same gesture: the '
      'sections leg reads after the scan commit, not before it',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.folder).thenReturn('/music');
        // the fake local database the home sections read from
        final db = <String>[];
        // a realistic scan takes time and commits its rows at the end
        when(() => library.scan()).thenAnswer((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          db.add('New Album');
          return const ScanReport(indexed: 1);
        });
        final vm = buildViewModel();

        final seenBySection = <List<String>>[];
        final sub = vm.refreshStream.listen((_) {
          seenBySection.add(List.of(db));
          vm.trackSectionRefresh(Future.value());
        });

        final report = await vm.refreshAll();
        await Future<void>.delayed(Duration.zero);

        expect(report.local?.indexed, 1);
        expect(
          seenBySection,
          [
            ['New Album'],
          ],
          reason:
              'the album the scan committed must be visible in the same '
              'gesture, not one pull late (BUG B lag-one-gesture)',
        );
        await sub.cancel();
        vm.dispose();
      },
    );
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
      verify(() => subsonic.rescanServers()).called(1);
      expect(emitted, isEmpty, reason: 'no change: no scan and no reload');
      await sub.cancel();
      vm.dispose();
    });

    test(
      'a resume retries every source: it clears the cached unreachable verdicts',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.scanIfChanged()).thenAnswer((_) async => false);
        final vm = buildViewModel();

        await vm.onResumed();

        verify(() => multiSource.clearUnreachableVerdicts()).called(1);
        vm.dispose();
      },
    );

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

    test(
      'a resume whose servers started a scan reloads the home even when the '
      'folder did not change',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.scanIfChanged()).thenAnswer((_) async => false);
        when(() => subsonic.rescanServers()).thenAnswer((_) async => 1);
        final vm = buildViewModel();

        final emitted = <bool>[];
        final sub = vm.refreshStream.listen(emitted.add);

        await vm.onResumed();
        await Future<void>.delayed(Duration.zero);

        verify(() => subsonic.rescanServers()).called(1);
        expect(emitted, [false]);
        await sub.cancel();
        vm.dispose();
      },
    );

    test(
      'a resume reaches the servers: an addition the mock scan commits is '
      'visible to the section reload the resume triggers',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.scanIfChanged()).thenAnswer((_) async => false);
        final serverIndex = <String>[];
        when(() => subsonic.rescanServers()).thenAnswer((_) async {
          serverIndex.add('New Album');
          return 1;
        });
        final vm = buildViewModel();

        final seenBySection = <List<String>>[];
        final sub = vm.refreshStream.listen((_) {
          seenBySection.add(List.of(serverIndex));
          vm.trackSectionRefresh(Future.value());
        });

        await vm.onResumed();
        await Future<void>.delayed(Duration.zero);

        expect(
          seenBySection,
          [
            ['New Album'],
          ],
          reason:
              'the section reload the resume triggered sees the server addition',
        );
        await sub.cancel();
        vm.dispose();
      },
    );

    test('a resume whose local scan throws is logged and does not crash', () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.scanIfChanged()).thenAnswer(
          (_) async => throw Exception("folder not accessible"),
        );
        final vm = buildViewModel();

        // the resume hook is fire-and-forget: a throwing check must not
        // produce an unhandled error
        await vm.onResumed();

        verify(() => subsonic.rescanServers()).called(1);
        vm.dispose();
      },
    );
  });

  group('cold start initial load', () {
    test(
      'an empty index with a configured folder scans before the gate settles',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.folder).thenReturn('/music');
        when(() => library.hasIndexedSongs).thenReturn(false);
        final gate = Completer<ScanReport>();
        when(() => library.scan()).thenAnswer((_) => gate.future);
        final vm = buildViewModel();

        var settled = false;
        unawaited(vm.initialLoad.then((_) => settled = true));
        await Future<void>.delayed(Duration.zero);

        expect(settled, isFalse, reason: 'the gate waits for the scan');
        verify(() => library.scan()).called(1);

        gate.complete(const ScanReport(indexed: 3));
        await vm.initialLoad;
        expect(settled, isTrue);
        vm.dispose();
      },
    );

    test(
      'a populated index does not scan: first paint is not blocked on a walk',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.folder).thenReturn('/music');
        when(() => library.hasIndexedSongs).thenReturn(true);
        final vm = buildViewModel();

        await vm.initialLoad;

        verifyNever(() => library.scan());
        vm.dispose();
      },
    );

    test('no folder resolves the gate without scanning', () async {
      when(() => supports.randomSeed).thenReturn(false);
      when(() => library.folder).thenReturn(null);
      final vm = buildViewModel();

      await vm.initialLoad;

      verifyNever(() => library.scan());
      verifyNever(() => library.hasIndexedSongs);
      vm.dispose();
    });

    test(
      'a failing cold-start scan is logged and does not block the gate',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.folder).thenReturn('/music');
        when(() => library.hasIndexedSongs).thenReturn(false);
        when(() => library.scan()).thenAnswer(
          (_) async => throw Exception('folder not readable'),
        );
        final vm = buildViewModel();

        // the gate completes without an error: the sections load with
        // whatever the sources returned and the next resume or pull asks again
        await vm.initialLoad;
        vm.dispose();
      },
    );

    test(
      'a section reads the index after the cold-start scan committed, not '
      'empty',
      () async {
        when(() => supports.randomSeed).thenReturn(false);
        when(() => library.folder).thenReturn('/music');
        when(() => library.hasIndexedSongs).thenReturn(false);
        // the fake index the sections read: a realistic scan takes time and
        // commits the folder's music at the end
        final index = <String>[];
        when(() => library.scan()).thenAnswer((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          index.add('Scanned Album');
          return const ScanReport(indexed: 1);
        });
        final vm = buildViewModel();

        // the section's data source records what the index held at read time
        List<String>? seenAtRead;
        final section = HomeSongListViewModel(
          dataSource: _IndexSnapshotDataSource(() {
            seenAtRead = List.of(index);
          }),
          homeViewModel: vm,
        );

        expect(section.status, FetchStatus.loading);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(section.status, FetchStatus.success);
        expect(
          seenAtRead,
          contains('Scanned Album'),
          reason:
              'the section read after the scan committed: a folder with '
              'pre-existing music is not shown as an empty home',
        );
        section.dispose();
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
}

/// A data source that snapshots the fake index at read time, so the test can
/// assert the section read after the cold-start scan committed rather than
/// before it.
class _IndexSnapshotDataSource implements HomeComponentDataSource<Song> {
  _IndexSnapshotDataSource(this._onRead);

  final void Function() _onRead;

  @override
  Future<Result<Iterable<Song>>> get(int count, {String? seed}) async {
    _onRead();
    return const Result.ok(<Song>[]);
  }
}
