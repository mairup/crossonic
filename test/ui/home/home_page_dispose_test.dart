/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/ui/home/components/artist_list.dart';
import 'package:crossonic/ui/home/components/artist_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/release_list.dart';
import 'package:crossonic/ui/home/components/release_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/song_list.dart';
import 'package:crossonic/ui/home/components/song_list_viewmodel.dart';
import 'package:crossonic/ui/home/home_page.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockHomeLayoutSettings extends Mock implements HomeLayoutSettings {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockSyncViewModel extends Mock implements SyncViewModel {}

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockHomeSnapshotStore extends Mock implements HomeSnapshotStore {}

final localServer = ServerConfig(
  id: AuthRepository.localServerId,
  label: "Local library",
  uri: Uri.parse("local://"),
  isLocal: true,
);

/// The home page is a tab that is disposed whenever the user leaves it (a
/// section tap, a tab switch to a stack that drops it), while a section's
/// server fetch is still in flight. Its view models must then keep their hands
/// off themselves: a `notifyListeners()` on a disposed `ChangeNotifier` throws
/// and the async continuation that fires it has nobody left to catch it.
void main() {
  setUpAll(() {
    registerFallbackValue(AlbumListType.starred);
  });

  late MockHomeLayoutSettings settings;
  late MockSubsonicRepository subsonic;
  late MockAuthRepository auth;
  late MockServerSupport supports;
  late MockMusicFoldersRepository musicFolders;
  late MockSyncViewModel sync;
  late MockLocalLibrarySource library;
  late MockSongDownloader downloader;
  late MockHomeSnapshotStore snapshotStore;
  late StreamController<void> musicFolderEvents;

  setUp(() {
    settings = MockHomeLayoutSettings();
    subsonic = MockSubsonicRepository();
    auth = MockAuthRepository();
    supports = MockServerSupport();
    musicFolders = MockMusicFoldersRepository();
    sync = MockSyncViewModel();
    library = MockLocalLibrarySource();
    downloader = MockSongDownloader();
    snapshotStore = MockHomeSnapshotStore();
    musicFolderEvents = StreamController<void>.broadcast();

    // the snapshot store reads nothing here: these tests drive the load
    // path, and an empty cache is exactly the "no snapshot yet" state
    when(() => snapshotStore.read(any())).thenAnswer((_) async => null);
    when(
      () => snapshotStore.currentSignature(),
    ).thenAnswer((_) async => 'gen:0');
    when(
      () => snapshotStore.saveIfChanged(any(), any(), any()),
    ).thenAnswer((_) async => true);
    when(() => snapshotStore.noteRescanPass()).thenAnswer((_) async {});

    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => sync.localSyncSupported).thenReturn(false);
    when(() => sync.syncFolderIsDefault).thenReturn(true);
    when(
      () => musicFolders.debounced,
    ).thenAnswer((_) => musicFolderEvents.stream);
    when(() => library.folder).thenReturn(null);
    when(() => downloader.retryFailedDownloads()).thenAnswer((_) async => 0);
    when(() => subsonic.rescanServers()).thenAnswer((_) async => 0);
    // the merged reads fan out over the registry: local only here
    when(() => auth.servers).thenReturn([localServer]);
    when(() => auth.isServerAuthenticated(any())).thenReturn(false);
  });

  tearDown(() async {
    await musicFolderEvents.close();
  });

  /// Pumps the real home page with a real [HomeViewModel] (the providers create
  /// and dispose it the way `MainPage` does) and the option under test.
  Future<void> pumpHome(
    WidgetTester tester,
    HomeContentOption option,
  ) async {
    when(() => settings.selectedOptions).thenReturn([option]);
    final multiSource = MultiSourceLibrary(
      authRepository: auth,
      subsonicRepository: subsonic,
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<SubsonicRepository>.value(value: subsonic),
          Provider<MultiSourceLibrary>.value(value: multiSource),
          Provider<HomeSnapshotStore>.value(value: snapshotStore),
          ChangeNotifierProvider<HomeViewModel>(
            create: (_) => HomeViewModel(
              settings: settings,
              subsonicRepository: subsonic,
              multiSourceLibrary: multiSource,
              musicFolders: musicFolders,
              sync: sync,
              localLibrary: library,
              downloader: downloader,
              snapshotStore: snapshotStore,
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: HomePage())),
      ),
    );
  }

  testWidgets(
    'a release section load that lands after the page is gone leaves the '
    'disposed view model alone',
    (tester) async {
      final gate = Completer<Result<Iterable<Album>>>();
      when(
        () => subsonic.getAlbumList(
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          serverId: "local",
        ),
      ).thenAnswer((_) => gate.future);

      await pumpHome(tester, HomeContentOption.recentlyAddedReleases);
      final viewModel = tester
          .element(find.byType(HomeReleaseList))
          .read<HomeReleaseListViewModel>();
      expect(viewModel.status, FetchStatus.loading);

      // the user tapped the section title and the page went away mid-fetch
      await tester.pumpWidget(const SizedBox());
      gate.complete(const Result.ok(<Album>[]));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        viewModel.status,
        FetchStatus.loading,
        reason: 'a disposed view model is not written to any more',
      );
    },
  );

  testWidgets(
    'an artist section load that lands after the page is gone leaves the '
    'disposed view model alone',
    (tester) async {
      final gate = Completer<Result<Iterable<Artist>>>();
      when(
        () => subsonic.getStarredArtists(serverId: "local"),
      ).thenAnswer((_) => gate.future);

      await pumpHome(tester, HomeContentOption.favoriteArtists);
      final viewModel = tester
          .element(find.byType(HomeArtistList))
          .read<HomeArtistListViewModel>();
      expect(viewModel.status, FetchStatus.loading);

      await tester.pumpWidget(const SizedBox());
      gate.complete(const Result.ok(<Artist>[]));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        viewModel.status,
        FetchStatus.loading,
        reason: 'a disposed view model is not written to any more',
      );
    },
  );

  testWidgets(
    'a song section load that lands after the page is gone leaves the '
    'disposed view model alone',
    (tester) async {
      final gate = Completer<Result<Iterable<Song>>>();
      when(
        () => subsonic.getStarredSongs(serverId: "local"),
      ).thenAnswer((_) => gate.future);

      await pumpHome(tester, HomeContentOption.favoriteSongs);
      final viewModel = tester
          .element(find.byType(HomeSongList))
          .read<HomeSongListViewModel>();
      expect(viewModel.status, FetchStatus.loading);

      await tester.pumpWidget(const SizedBox());
      gate.complete(const Result.ok(<Song>[]));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        viewModel.status,
        FetchStatus.loading,
        reason: 'a disposed view model is not written to any more',
      );
    },
  );

  testWidgets(
    'a resume whose scan lands after the page is gone does not refresh a '
    'closed home view model',
    (tester) async {
      final scanned = Completer<bool>();
      when(() => library.scanIfChanged()).thenAnswer((_) => scanned.future);
      when(
        () => subsonic.getAlbumList(
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          serverId: "local",
        ),
      ).thenAnswer((_) async => const Result.ok(<Album>[]));

      await pumpHome(tester, HomeContentOption.recentlyAddedReleases);
      final home = tester.element(find.byType(HomePage)).read<HomeViewModel>();

      // the app came back to the foreground, then the page was dropped before
      // the scan finished (the lifecycle hook reaches the view model through a
      // static, so it outlives the page)
      unawaited(home.onResumed());
      await tester.pumpWidget(const SizedBox());
      scanned.complete(true);
      await tester.pump();

      expect(tester.takeException(), isNull);
    },
  );
}
