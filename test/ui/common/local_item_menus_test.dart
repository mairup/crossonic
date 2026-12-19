/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/albumid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/artistid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/ui/common/album_grid_cell.dart';
import 'package:crossonic/ui/common/album_list_item.dart';
import 'package:crossonic/ui/common/artist_grid_cell.dart';
import 'package:crossonic/ui/common/artist_list_item.dart';
import 'package:crossonic/ui/common/dialogs/media_info_viewmodel.dart';
import 'package:crossonic/ui/common/song_list_item.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockCoverRepository extends Mock implements CoverRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockAuthRepository extends Mock implements AuthRepository {}

final _localConnection = Connection(
  baseUri: Uri.parse('local://local'),
  auth: EmptyAuth(),
  supportsPost: false,
  serverId: 'local',
);

final _serverConnection = Connection(
  baseUri: Uri.parse('https://music.example.com'),
  auth: EmptyAuth(),
  supportsPost: false,
);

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

Album makeAlbum(String id) => Album(
  id: id,
  name: 'Album',
  coverId: 'cover',
  releaseDate: null,
  originalDate: null,
  songs: const [],
  songCount: 0,
  displayArtist: 'Artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  version: null,
  musicBrainzId: null,
);

Artist makeArtist(String id) => Artist(
  id: id,
  name: 'Artist',
  coverId: 'cover',
  albums: null,
  albumCount: 0,
  genres: const [],
);

void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(FavoriteType.album);
    registerFallbackValue(FavoriteType.artist);
    registerFallbackValue(SyncCollectionType.album);
    registerFallbackValue(SyncCollectionType.artist);
    registerFallbackValue(_serverConnection);
  });

  group('local library menu entries', () {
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
      // CoverArt reads the cover generation on every build; an unstubbed
      // mock would return null and break the provider.
      when(() => cover.coverGeneration(any())).thenReturn(0);

      when(() => favorites.isFavorite(any(), any())).thenReturn(false);
      when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
      when(() => downloader.localSyncSupported).thenReturn(true);
      when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
      when(() => downloader.syncProgress())
          .thenAnswer((_) async => const SyncProgress());
      when(() => cover.loadCoverFile(any(), any()))
          .thenAnswer((_) async => throw Exception('no cover'));
    });

    List<InheritedProvider> providers() => [
      ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
      Provider<SubsonicRepository>.value(value: subsonic),
      Provider<PlaybackManager>.value(value: playback),
      ChangeNotifierProvider<SongDownloader>.value(value: downloader),
      Provider<CoverRepository>.value(value: cover),
    ];

    Future<void> pumpSong(WidgetTester tester, Song song) => tester.pumpWidget(
      MultiProvider(
        providers: providers(),
        child: MaterialApp(
          home: Scaffold(
            body: SongListItem(
              song: song,
              showPlaybackStatus: false,
              webDownload: false,
            ),
          ),
        ),
      ),
    );

    Future<void> pumpAlbum(WidgetTester tester, Album album) =>
        tester.pumpWidget(
          MultiProvider(
            providers: providers(),
            child: MaterialApp(
              home: Scaffold(body: AlbumListItem(album: album)),
            ),
          ),
        );

    Future<void> pumpArtist(WidgetTester tester, Artist artist) =>
        tester.pumpWidget(
          MultiProvider(
            providers: providers(),
            child: MaterialApp(
              home: Scaffold(body: ArtistListItem(artist: artist)),
            ),
          ),
        );

    Future<void> pumpAlbumGrid(WidgetTester tester, Album album) {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      return tester.pumpWidget(
        MultiProvider(
          providers: providers(),
          child: MaterialApp(
            // Context menus render in a fixed-width toolbar; the test font
            // draws every glyph full-width, so scale the labels to fit.
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(0.5)),
              child: child!,
            ),
            home: Scaffold(
              body: SizedBox(
                width: 240,
                height: 320,
                child: AlbumGridCell(album: album),
              ),
            ),
          ),
        ),
      );
    }

    Future<void> pumpArtistGrid(WidgetTester tester, Artist artist) {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      return tester.pumpWidget(
        MultiProvider(
          providers: providers(),
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(0.5)),
              child: child!,
            ),
            home: Scaffold(
              body: SizedBox(
                width: 240,
                height: 320,
                child: ArtistGridCell(artist: artist),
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

    Future<void> openGridMenu(WidgetTester tester, Type cell) async {
      await tester.longPress(find.byType(cell));
      await tester.pumpAndSettle();
    }

    testWidgets('a local song menu shows no Sync, Download or Share', (
      tester,
    ) async {
      await pumpSong(tester, makeSong('local:abc'));
      await openMenu(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsNothing);
      expect(find.text('Synced'), findsNothing);
      expect(find.text('Download'), findsNothing);
      expect(find.text('Share'), findsNothing);
    });

    testWidgets('a server song menu shows Sync, Download and Share', (
      tester,
    ) async {
      await pumpSong(tester, makeSong('srv1:123'));
      await openMenu(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsOneWidget);
      expect(find.text('Synced'), findsNothing);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
    });

    testWidgets('a local album menu shows no Sync or Share', (tester) async {
      await pumpAlbum(tester, makeAlbum('local:abc'));
      await openMenu(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsNothing);
      expect(find.text('Synced'), findsNothing);
      expect(find.text('Download'), findsNothing);
      expect(find.text('Share'), findsNothing);
    });

    testWidgets('a server album menu shows Sync and Share', (tester) async {
      await pumpAlbum(tester, makeAlbum('srv1:123'));
      await openMenu(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
    });

    testWidgets('a local artist menu shows no Sync or Share', (tester) async {
      await pumpArtist(tester, makeArtist('local:abc'));
      await openMenu(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsNothing);
      expect(find.text('Synced'), findsNothing);
      expect(find.text('Download'), findsNothing);
      expect(find.text('Share'), findsNothing);
    });

    testWidgets('a server artist menu shows Sync and Share', (tester) async {
      await pumpArtist(tester, makeArtist('srv1:123'));
      await openMenu(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
    });

    testWidgets('a local album tile menu shows no Sync or Share', (
      tester,
    ) async {
      await pumpAlbumGrid(tester, makeAlbum('local:abc'));
      await openGridMenu(tester, AlbumGridCell);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsNothing);
      expect(find.text('Synced'), findsNothing);
      expect(find.text('Download'), findsNothing);
      expect(find.text('Share'), findsNothing);
    });

    testWidgets('a server album tile menu shows Sync and Share', (
      tester,
    ) async {
      await pumpAlbumGrid(tester, makeAlbum('srv1:123'));
      await openGridMenu(tester, AlbumGridCell);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
    });

    testWidgets('a local artist tile menu shows no Sync or Share', (
      tester,
    ) async {
      await pumpArtistGrid(tester, makeArtist('local:abc'));
      await openGridMenu(tester, ArtistGridCell);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsNothing);
      expect(find.text('Synced'), findsNothing);
      expect(find.text('Download'), findsNothing);
      expect(find.text('Share'), findsNothing);
    });

    testWidgets('a server artist tile menu shows Sync and Share', (
      tester,
    ) async {
      await pumpArtistGrid(tester, makeArtist('srv1:123'));
      await openGridMenu(tester, ArtistGridCell);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Sync'), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
    });
  });

  group('MediaInfoDialogViewModel', () {
    late MockSubsonicService service;
    late MockAuthRepository auth;

    setUp(() {
      service = MockSubsonicService();
      auth = MockAuthRepository();
      when(() => auth.con).thenReturn(_serverConnection);
      when(() => auth.connectionFor('local')).thenReturn(_localConnection);
      when(() => auth.serverFeatures)
          .thenReturn(ValueNotifier(ServerFeatures()));
    });

    test('song local id uses connectionFor(local) and raw id', () async {
      when(() => service.getSong(_localConnection, 'abc'))
          .thenAnswer((_) async => Result.ok(_makeSong(id: 'abc')));

      final vm = MediaInfoDialogViewModel.song(
        subsonicService: service,
        authRepository: auth,
        id: 'local:abc',
      );
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(() => auth.connectionFor('local')).called(1);
      verify(() => service.getSong(_localConnection, 'abc')).called(1);
      vm.dispose();
    });

    test('album local id uses connectionFor(local) and raw id', () async {
      when(() => service.getAlbum(_localConnection, 'abc'))
          .thenAnswer((_) async => Result.ok(_makeAlbum(id: 'abc')));

      final vm = MediaInfoDialogViewModel.album(
        subsonicService: service,
        authRepository: auth,
        id: 'local:abc',
      );
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(() => auth.connectionFor('local')).called(1);
      verify(() => service.getAlbum(_localConnection, 'abc')).called(1);
      vm.dispose();
    });

    test('artist local id uses connectionFor(local) and raw id', () async {
      when(() => service.getArtist(_localConnection, 'abc'))
          .thenAnswer((_) async => Result.ok(_makeArtist(id: 'abc')));

      final vm = MediaInfoDialogViewModel.artist(
        subsonicService: service,
        authRepository: auth,
        id: 'local:abc',
      );
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(() => auth.connectionFor('local')).called(1);
      verify(() => service.getArtist(_localConnection, 'abc')).called(1);
      vm.dispose();
    });

    test('song unscoped id uses con and the id unchanged', () async {
      when(() => service.getSong(_serverConnection, 's1'))
          .thenAnswer((_) async => Result.ok(_makeSong(id: 's1')));

      final vm = MediaInfoDialogViewModel.song(
        subsonicService: service,
        authRepository: auth,
        id: 's1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(() => auth.con).called(1);
      verify(() => service.getSong(_serverConnection, 's1')).called(1);
      vm.dispose();
    });

    test('album unscoped id uses con and the id unchanged', () async {
      when(() => service.getAlbum(_serverConnection, 'a1'))
          .thenAnswer((_) async => Result.ok(_makeAlbum(id: 'a1')));

      final vm = MediaInfoDialogViewModel.album(
        subsonicService: service,
        authRepository: auth,
        id: 'a1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(() => auth.con).called(1);
      verify(() => service.getAlbum(_serverConnection, 'a1')).called(1);
      vm.dispose();
    });

    test('artist unscoped id uses con and the id unchanged', () async {
      when(() => service.getArtist(_serverConnection, 'ar1'))
          .thenAnswer((_) async => Result.ok(_makeArtist(id: 'ar1')));

      final vm = MediaInfoDialogViewModel.artist(
        subsonicService: service,
        authRepository: auth,
        id: 'ar1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(() => auth.con).called(1);
      verify(() => service.getArtist(_serverConnection, 'ar1')).called(1);
      vm.dispose();
    });

    test('song error becomes failure and notifies listeners', () async {
      when(() => service.getSong(any(), any()))
          .thenAnswer((_) async => Result.error(Exception('network')));

      final vm = MediaInfoDialogViewModel.song(
        subsonicService: service,
        authRepository: auth,
        id: 's1',
      );
      var notifications = 0;
      vm.addListener(() => notifications++);
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.failure);
      expect(notifications, greaterThan(0));
      vm.dispose();
    });

    test('album error becomes failure and notifies listeners', () async {
      when(() => service.getAlbum(any(), any()))
          .thenAnswer((_) async => Result.error(Exception('network')));

      final vm = MediaInfoDialogViewModel.album(
        subsonicService: service,
        authRepository: auth,
        id: 'a1',
      );
      var notifications = 0;
      vm.addListener(() => notifications++);
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.failure);
      expect(notifications, greaterThan(0));
      vm.dispose();
    });

    test('artist error becomes failure and notifies listeners', () async {
      when(() => service.getArtist(any(), any()))
          .thenAnswer((_) async => Result.error(Exception('network')));

      final vm = MediaInfoDialogViewModel.artist(
        subsonicService: service,
        authRepository: auth,
        id: 'ar1',
      );
      var notifications = 0;
      vm.addListener(() => notifications++);
      await Future<void>.delayed(Duration.zero);

      expect(vm.status, FetchStatus.failure);
      expect(notifications, greaterThan(0));
      vm.dispose();
    });
  });
}

// ---- builders ----

ChildModel _makeSong({String id = 's1'}) => ChildModel(
  id: id,
  parent: null,
  isDir: false,
  title: 'T',
  album: null,
  artist: null,
  track: null,
  year: null,
  genre: null,
  coverArt: null,
  size: null,
  contentType: null,
  suffix: null,
  transcodedContentType: null,
  transcodedSuffix: null,
  duration: null,
  bitRate: null,
  bitDepth: null,
  samplingRate: null,
  channelCount: null,
  path: null,
  isVideo: null,
  userRating: null,
  averageRating: null,
  playCount: null,
  discNumber: null,
  created: null,
  starred: null,
  albumId: null,
  artistId: null,
  type: null,
  mediaType: null,
  bookmarkPosition: null,
  originalWidth: null,
  originalHeight: null,
  played: null,
  bpm: null,
  comment: null,
  sortName: null,
  musicBrainzId: null,
  genres: null,
  artists: null,
  displayArtist: null,
  albumArtists: null,
  displayAlbumArtist: null,
  contributors: null,
  displayComposer: null,
  moods: null,
  replayGain: null,
  explicitStatus: null,
  originalReleaseDate: null,
  releaseDate: null,
);

AlbumID3Model _makeAlbum({String id = 'a1'}) => AlbumID3Model(
  id: id,
  name: 'Album',
  version: null,
  artist: null,
  artistId: null,
  coverArt: null,
  songCount: 0,
  duration: 120,
  playCount: null,
  created: DateTime(2024),
  starred: null,
  year: null,
  genre: null,
  played: null,
  userRating: null,
  averageRating: null,
  recordLabels: null,
  musicBrainzId: null,
  releaseMbid: null,
  genres: null,
  artists: null,
  displayArtist: null,
  releaseTypes: null,
  moods: null,
  sortName: null,
  originalReleaseDate: null,
  releaseDate: null,
  isCompilation: null,
  explicitStatus: null,
  discTitles: null,
  song: null,
);

ArtistID3Model _makeArtist({String id = 'ar1'}) => ArtistID3Model(
  id: id,
  name: 'Artist',
  coverArt: null,
  artistImageUrl: null,
  albumCount: null,
  starred: null,
  musicBrainzId: null,
  sortName: null,
  roles: null,
  userRating: null,
  averageRating: null,
  album: null,
);
