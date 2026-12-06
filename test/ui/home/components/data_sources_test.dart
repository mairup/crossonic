/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/ui/home/components/favorite_artists_datasource.dart';
import 'package:crossonic/ui/home/components/favorite_songs_datasource.dart';
import 'package:crossonic/ui/home/components/random_artists_datasource.dart';
import 'package:crossonic/ui/home/components/random_songs_datasource.dart';
import 'package:crossonic/ui/home/components/releases_datasource.dart';
import 'package:crossonic/ui/home/components/song_list_viewmodel.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockHomeViewModel extends Mock implements HomeViewModel {}

final localServer = ServerConfig(
  id: AuthRepository.localServerId,
  label: "Local library",
  uri: Uri.parse("local://"),
  isLocal: true,
);

ServerConfig server(String id) => ServerConfig(
  id: id,
  label: id,
  uri: Uri.parse("https://$id.example"),
);

Song makeSong({
  required String id,
  String title = "Title",
  String artist = "Artist",
  String albumName = "Album",
  int durationMs = 60000,
}) => Song(
  id: id,
  coverId: id,
  title: title,
  displayArtist: artist,
  artists: [(id: "ar1", name: artist)],
  album: (id: "al1", name: albumName),
  genres: const [],
  duration: Duration(milliseconds: durationMs),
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

Album makeAlbum({
  required String id,
  String name = "Album",
  String artist = "Artist",
  int? year,
}) => Album(
  id: id,
  name: name,
  coverId: id,
  releaseDate: year == null ? null : Date(year: year),
  originalDate: null,
  songs: null,
  songCount: 0,
  displayArtist: artist,
  artists: [(id: "ar1", name: artist)],
  discTitles: const {},
  releaseType: ReleaseType.album,
  version: null,
  musicBrainzId: null,
);

Artist makeArtist({required String id, required String name}) => Artist(
  id: id,
  name: name,
  coverId: id,
  albums: null,
  albumCount: null,
  genres: null,
);

/// The home section data sources read the merged multi-source library, so
/// every section is the union of the local source and the authenticated
/// servers with no duplicate rows. A source that fails is skipped; only when
/// every source failed does the section keep its failure state.
void main() {
  setUpAll(() {
    registerFallbackValue(AlbumListType.starred);
  });

  late MockAuthRepository auth;
  late MockSubsonicRepository subsonic;
  late MultiSourceLibrary library;

  setUp(() {
    auth = MockAuthRepository();
    subsonic = MockSubsonicRepository();
    library = MultiSourceLibrary(
      authRepository: auth,
      subsonicRepository: subsonic,
    );
    // the card's fixture: the local source plus ONE server, both contributing
    when(() => auth.servers).thenReturn([localServer, server("srvA")]);
    when(() => auth.isServerAuthenticated(any())).thenAnswer((invocation) {
      final id = invocation.positionalArguments.single as String;
      return id == "srvA";
    });
  });

  void stubStarred(String serverId, List<Song> songs) {
    when(
      () => subsonic.getStarredSongs(serverId: serverId),
    ).thenAnswer((_) async => Result.ok(songs));
  }

  void stubStarredFailing(String serverId) {
    when(
      () => subsonic.getStarredSongs(serverId: serverId),
    ).thenAnswer((_) async => Result.error(Exception("unreachable")));
  }

  void stubRandom(String serverId, List<Song> Function(String? seed) songs) {
    when(
      () => subsonic.getRandomSongs(
        count: any(named: "count"),
        seed: any(named: "seed"),
        serverId: serverId,
      ),
    ).thenAnswer((invocation) async {
      final seed = invocation.namedArguments[#seed] as String?;
      return Result.ok(songs(seed));
    });
  }

  void stubRandomFailing(String serverId) {
    when(
      () => subsonic.getRandomSongs(
        count: any(named: "count"),
        seed: any(named: "seed"),
        serverId: serverId,
      ),
    ).thenAnswer((_) async => Result.error(Exception("unreachable")));
  }

  void stubAlbums(String serverId, List<Album> Function(int size) albums) {
    when(
      () => subsonic.getAlbumList(
        any(),
        size: any(named: "size"),
        offset: any(named: "offset"),
        seed: any(named: "seed"),
        serverId: serverId,
      ),
    ).thenAnswer((invocation) async {
      final size = invocation.namedArguments[#size] as int;
      return Result.ok(albums(size));
    });
  }

  void stubAlbumsFailing(String serverId) {
    when(
      () => subsonic.getAlbumList(
        any(),
        size: any(named: "size"),
        offset: any(named: "offset"),
        seed: any(named: "seed"),
        serverId: serverId,
      ),
    ).thenAnswer((_) async => Result.error(Exception("unreachable")));
  }

  void stubArtists(String serverId, List<Artist> artists) {
    when(
      () => subsonic.getArtists(serverId: serverId),
    ).thenAnswer((_) async => Result.ok(artists));
  }

  void stubArtistsFailing(String serverId) {
    when(
      () => subsonic.getArtists(serverId: serverId),
    ).thenAnswer((_) async => Result.error(Exception("unreachable")));
  }

  void stubStarredArtists(String serverId, List<Artist> artists) {
    when(
      () => subsonic.getStarredArtists(serverId: serverId),
    ).thenAnswer((_) async => Result.ok(artists));
  }

  void stubStarredArtistsFailing(String serverId) {
    when(
      () => subsonic.getStarredArtists(serverId: serverId),
    ).thenAnswer((_) async => Result.error(Exception("unreachable")));
  }

  group('favorite songs', () {
    test('each section gets the union with no duplicate rows', () async {
      // "Shared" is starred on both sources: one row, the local copy wins
      stubStarred("local", [
        makeSong(id: "local:s1", title: "Shared"),
        makeSong(id: "local:s2", title: "Local Only"),
      ]);
      stubStarred("srvA", [
        makeSong(id: "srvA:9", title: "Shared"),
        makeSong(id: "srvA:3", title: "Server Only"),
      ]);

      final result = await FavoriteSongsDataSource(library: library).get(10);

      expect(result, isA<Ok<Iterable<Song>>>());
      final songs = (result as Ok<Iterable<Song>>).value.toList();
      expect(songs, hasLength(3), reason: "the duplicate collapses");
      expect(
        songs.map((s) => s.id),
        containsAll(["local:s1", "local:s2", "srvA:3"]),
      );
      expect(
        songs.any((s) => s.id == "srvA:9"),
        isFalse,
        reason: "the losing server copy is dropped",
      );
    });

    test('count slices the merged union', () async {
      stubStarred("local", [
        makeSong(id: "local:s1", title: "One"),
        makeSong(id: "local:s2", title: "Two"),
        makeSong(id: "local:s3", title: "Three"),
      ]);
      stubStarred("srvA", []);

      final result = await FavoriteSongsDataSource(library: library).get(2);

      expect((result as Ok<Iterable<Song>>).value, hasLength(2));
    });

    test('a second server throwing still populates the section', () async {
      stubStarred("local", [makeSong(id: "local:s1")]);
      stubStarredFailing("srvA");

      final result = await FavoriteSongsDataSource(library: library).get(10);

      expect(result, isA<Ok<Iterable<Song>>>());
      final songs = (result as Ok<Iterable<Song>>).value.toList();
      expect(songs.map((s) => s.id), ["local:s1"]);
    });

    test('a section where all sources fail keeps its failure state', () async {
      stubStarredFailing("local");
      stubStarredFailing("srvA");

      final result = await FavoriteSongsDataSource(library: library).get(10);

      expect(result, isA<Err<Iterable<Song>>>());
    });
  });

  group('random songs', () {
    test('each section gets the union with no duplicate rows', () async {
      stubRandom("local", (seed) => [
        makeSong(id: "local:r1", title: "Shared"),
        makeSong(id: "local:r2", title: "Local Only"),
      ]);
      stubRandom("srvA", (seed) => [
        makeSong(id: "srvA:9", title: "Shared"),
        makeSong(id: "srvA:3", title: "Server Only"),
      ]);

      final result = await RandomSongsDataSource(library: library).get(
        10,
        seed: "home-seed",
      );

      final songs = (result as Ok<Iterable<Song>>).value.toList();
      expect(songs, hasLength(3), reason: "the duplicate collapses");
      expect(
        songs.map((s) => s.id),
        containsAll(["local:r1", "local:r2", "srvA:3"]),
      );
    });

    test('one seed goes to every source', () async {
      final seeds = <String?>[];
      when(
        () => subsonic.getRandomSongs(
          count: any(named: "count"),
          seed: any(named: "seed"),
          serverId: any(named: "serverId"),
        ),
      ).thenAnswer((invocation) async {
        seeds.add(invocation.namedArguments[#seed] as String?);
        return const Result.ok(<Song>[]);
      });

      await RandomSongsDataSource(library: library).get(10, seed: "one-seed");

      expect(seeds, ["one-seed", "one-seed"]);
    });

    test('a second server throwing still populates the section', () async {
      stubRandom("local", (seed) => [makeSong(id: "local:r1")]);
      stubRandomFailing("srvA");

      final result = await RandomSongsDataSource(library: library).get(10);

      final songs = (result as Ok<Iterable<Song>>).value.toList();
      expect(songs.map((s) => s.id), ["local:r1"]);
    });

    test('a section where all sources fail keeps its failure state', () async {
      stubRandomFailing("local");
      stubRandomFailing("srvA");

      final result = await RandomSongsDataSource(library: library).get(10);

      expect(result, isA<Err<Iterable<Song>>>());
    });
  });

  group('releases', () {
    test('each section gets the union with no duplicate rows', () async {
      stubAlbums("local", (size) => [
        makeAlbum(id: "local:al1", name: "Shared Album"),
        makeAlbum(id: "local:al2", name: "Local Album"),
      ]);
      stubAlbums("srvA", (size) => [
        makeAlbum(id: "srvA:11", name: "Shared Album"),
        makeAlbum(id: "srvA:12", name: "Server Album"),
      ]);

      final result = await ReleasesDataSource(
        mode: AlbumsSortMode.recentlyAdded,
        library: library,
      ).get(20);

      final albums = (result as Ok<Iterable<Album>>).value.toList();
      expect(albums, hasLength(3), reason: "the duplicate collapses");
      expect(
        albums.map((a) => a.id),
        containsAll(["local:al1", "local:al2", "srvA:12"]),
      );
      expect(
        albums.any((a) => a.id == "srvA:11"),
        isFalse,
        reason: "the losing server copy is dropped",
      );
    });

    test('a second server throwing still populates the section', () async {
      stubAlbums("local", (size) => [makeAlbum(id: "local:al1")]);
      stubAlbumsFailing("srvA");

      final result = await ReleasesDataSource(
        mode: AlbumsSortMode.recentlyAdded,
        library: library,
      ).get(20);

      final albums = (result as Ok<Iterable<Album>>).value.toList();
      expect(albums.map((a) => a.id), ["local:al1"]);
    });

    test('a section where all sources fail keeps its failure state', () async {
      stubAlbumsFailing("local");
      stubAlbumsFailing("srvA");

      final result = await ReleasesDataSource(
        mode: AlbumsSortMode.recentlyAdded,
        library: library,
      ).get(20);

      expect(result, isA<Err<Iterable<Album>>>());
    });
  });

  group('favorite artists', () {
    test('each section gets the union with no duplicate rows', () async {
      stubStarredArtists("local", [
        makeArtist(id: "local:ar1", name: "Shared Artist"),
        makeArtist(id: "local:ar2", name: "Local Artist"),
      ]);
      stubStarredArtists("srvA", [
        makeArtist(id: "srvA:5", name: "Shared Artist"),
        makeArtist(id: "srvA:6", name: "Server Artist"),
      ]);

      final result = await FavoriteArtistsDataSource(library: library).get(20);

      final artists = (result as Ok<Iterable<Artist>>).value.toList();
      expect(artists, hasLength(3), reason: "the duplicate collapses");
      expect(
        artists.map((a) => a.id),
        containsAll(["local:ar1", "local:ar2", "srvA:6"]),
      );
    });

    test('a second server throwing still populates the section', () async {
      stubStarredArtists("local", [makeArtist(id: "local:ar1", name: "A")]);
      stubStarredArtistsFailing("srvA");

      final result = await FavoriteArtistsDataSource(library: library).get(20);

      final artists = (result as Ok<Iterable<Artist>>).value.toList();
      expect(artists.map((a) => a.id), ["local:ar1"]);
    });

    test('a section where all sources fail keeps its failure state', () async {
      stubStarredArtistsFailing("local");
      stubStarredArtistsFailing("srvA");

      final result = await FavoriteArtistsDataSource(library: library).get(20);

      expect(result, isA<Err<Iterable<Artist>>>());
    });
  });

  group('random artists', () {
    test('each section gets the union with no duplicate rows', () async {
      stubArtists("local", [
        makeArtist(id: "local:ar1", name: "Shared Artist"),
        makeArtist(id: "local:ar2", name: "Local Artist"),
      ]);
      stubArtists("srvA", [
        makeArtist(id: "srvA:5", name: "Shared Artist"),
        makeArtist(id: "srvA:6", name: "Server Artist"),
      ]);

      final result = await RandomArtistsDataSource(library: library).get(
        20,
        seed: "home-seed",
      );

      final artists = (result as Ok<Iterable<Artist>>).value.toList();
      expect(artists, hasLength(3), reason: "the duplicate collapses");
      expect(
        artists.map((a) => a.id),
        containsAll(["local:ar1", "local:ar2", "srvA:6"]),
      );
    });

    test('a second server throwing still populates the section', () async {
      stubArtists("local", [makeArtist(id: "local:ar1", name: "A")]);
      stubArtistsFailing("srvA");

      final result = await RandomArtistsDataSource(library: library).get(20);

      final artists = (result as Ok<Iterable<Artist>>).value.toList();
      expect(artists.map((a) => a.id), ["local:ar1"]);
    });

    test('a section where all sources fail keeps its failure state', () async {
      stubArtistsFailing("local");
      stubArtistsFailing("srvA");

      final result = await RandomArtistsDataSource(library: library).get(20);

      expect(result, isA<Err<Iterable<Artist>>>());
    });
  });

  group('section view model', () {
    test('a section where all sources fail keeps its failure state', () async {
      stubStarredFailing("local");
      stubStarredFailing("srvA");

      final home = MockHomeViewModel();
      when(() => home.seed).thenReturn(null);
      when(() => home.initialLoad).thenAnswer((_) async {});
      final section = HomeSongListViewModel(
        dataSource: FavoriteSongsDataSource(library: library),
        homeViewModel: home,
      );
      await Future<void>.delayed(Duration.zero);

      expect(section.status, FetchStatus.failure);
      expect(section.songs, isEmpty);
      section.dispose();
    });
  });
}