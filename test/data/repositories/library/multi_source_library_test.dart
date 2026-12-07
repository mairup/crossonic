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
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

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

void main() {
  setUpAll(() {
    registerFallbackValue(AlbumListType.starred);
    registerFallbackValue(<Song>[]);
    registerFallbackValue(<Album>[]);
    registerFallbackValue(<Artist>[]);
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
  });

  /// The registry order the merge reads use: local first, then the given
  /// servers, with [authenticated] deciding which real servers contribute.
  void stubRegistry({
    required List<ServerConfig> servers,
    Set<String> authenticated = const {},
  }) {
    when(() => auth.servers).thenReturn(servers);
    when(() => auth.isServerAuthenticated(any())).thenAnswer((invocation) {
      final id = invocation.positionalArguments.single as String;
      return authenticated.contains(id);
    });
  }

  void stubStarred(String serverId, List<Song> songs) {
    when(
      () => subsonic.getStarredSongs(serverId: serverId),
    ).thenAnswer((_) async => Result.ok(songs));
  }

  void stubStarredThrowing(String serverId) {
    when(
      () => subsonic.getStarredSongs(serverId: serverId),
    ).thenAnswer((_) async => Result.error(Exception("unreachable")));
  }

  void stubRandom(String serverId, List<Song> Function(String seed) songs) {
    when(
      () => subsonic.getRandomSongs(
        count: any(named: "count"),
        seed: any(named: "seed"),
        serverId: serverId,
      ),
    ).thenAnswer((invocation) async {
      final seed = invocation.namedArguments[#seed] as String;
      return Result.ok(songs(seed));
    });
  }

  void stubAlbums(
    String serverId,
    List<Album> Function(int size) albums, {
    void Function(int size, int offset)? record,
  }) {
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
      final offset = invocation.namedArguments[#offset] as int;
      record?.call(size, offset);
      return Result.ok(albums(size));
    });
  }

  void stubArtists(String serverId, List<Artist> artists) {
    when(
      () => subsonic.getArtists(serverId: serverId),
    ).thenAnswer((_) async => Result.ok(artists));
  }

  void stubStarredArtists(String serverId, List<Artist> artists) {
    when(
      () => subsonic.getStarredArtists(serverId: serverId),
    ).thenAnswer((_) async => Result.ok(artists));
  }

  void stubStarredArtistsThrowing(String serverId) {
    when(
      () => subsonic.getStarredArtists(serverId: serverId),
    ).thenAnswer((_) async => Result.error(Exception("unreachable")));
  }

  group("starredSongs", () {
    test("collapses the same song on local and two servers to one local row", () async {
      stubRegistry(
        servers: [localServer, server("srvA"), server("srvB")],
        authenticated: {"srvA", "srvB"},
      );
      // Same recording everywhere: only the ids and the star source differ.
      stubStarred("local", [
        makeSong(id: "local:s1", title: "Same Song"),
      ]);
      stubStarred("srvA", [
        makeSong(id: "srvA:9", title: "Same Song"),
      ]);
      stubStarred("srvB", [
        makeSong(id: "srvB:7", title: "Same Song"),
      ]);

      final result = await library.starredSongs();

      expect(result.items, hasLength(1), reason: "one row per recording");
      expect(
        result.items.single.id,
        "local:s1",
        reason: "the local copy wins",
      );
      expect(result.failures, isEmpty);
    });

    test("keeps a song that only one server stars", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubStarred("local", [makeSong(id: "local:s1", title: "Local Only")]);
      stubStarred("srvA", [
        makeSong(id: "local:s1", title: "Local Only"),
        makeSong(id: "srvA:2", title: "Server Only"),
      ]);

      final result = await library.starredSongs();

      expect(result.items.map((s) => s.id), containsAll([
        "local:s1",
        "srvA:2",
      ]));
      expect(result.items, hasLength(2));
    });

    test("a throwing server is listed as a failure and does not abort the rest", () async {
      stubRegistry(
        servers: [localServer, server("srvA"), server("srvB")],
        authenticated: {"srvA", "srvB"},
      );
      stubStarred("local", [makeSong(id: "local:s1")]);
      stubStarredThrowing("srvA");
      stubStarred("srvB", [makeSong(id: "srvB:2", title: "Other Song")]);

      final result = await library.starredSongs();

      expect(result.items, hasLength(2), reason: "the reachable sources still render");
      expect(result.failures, hasLength(1));
      expect(result.failures.single.serverId, "srvA");
      expect(result.failures.single.error, isA<Exception>());
    });

    test("a server that throws an exception (not an Err result) is also guarded", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubStarred("local", [makeSong(id: "local:s1")]);
      when(
        () => subsonic.getStarredSongs(serverId: "srvA"),
      ).thenThrow(StateError("socket blew up"));

      final result = await library.starredSongs();

      expect(result.items, hasLength(1));
      expect(result.failures.single.serverId, "srvA");
      expect(result.failures.single.error, isA<StateError>());
    });

    test("zero real servers means local only", () async {
      stubRegistry(servers: [localServer]);
      stubStarred("local", [makeSong(id: "local:s1")]);

      final result = await library.starredSongs();

      expect(result.items, hasLength(1));
      expect(result.items.single.id, "local:s1");
      expect(result.failures, isEmpty);
      final captured =
          verify(
            () => subsonic.getStarredSongs(serverId: captureAny(named: "serverId")),
          ).captured;
      expect(captured, ["local"], reason: "the local source is the only one read");
    });

    test("logged-out servers are never contacted", () async {
      stubRegistry(
        servers: [localServer, server("srvA"), server("srvB")],
        authenticated: {"srvA"},
      );
      stubStarred("local", [makeSong(id: "local:s1")]);
      stubStarred("srvA", [makeSong(id: "srvA:2", title: "Other Song")]);

      final result = await library.starredSongs();

      expect(result.items, hasLength(2));
      verifyNever(
        () => subsonic.getStarredSongs(serverId: "srvB"),
      );
    });

    test("limit slices the merged list", () async {
      stubRegistry(servers: [localServer, server("srvA")], authenticated: {"srvA"});
      stubStarred("local", [
        makeSong(id: "local:s1", title: "One"),
        makeSong(id: "local:s2", title: "Two"),
        makeSong(id: "local:s3", title: "Three"),
      ]);
      stubStarred("srvA", [makeSong(id: "srvA:9", title: "Nine")]);

      final result = await library.starredSongs(limit: 2);

      expect(result.items, hasLength(2));
    });
  });

  group("starredArtists", () {
    test("collapses the same artist on local and a server to one local row", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubStarredArtists("local", [
        makeArtist(id: "local:ar1", name: "Same Artist"),
      ]);
      stubStarredArtists("srvA", [
        makeArtist(id: "srvA:5", name: "Same Artist"),
      ]);

      final result = await library.starredArtists();

      expect(result.items, hasLength(1), reason: "one row per artist");
      expect(result.items.single.id, "local:ar1", reason: "the local copy wins");
      expect(result.failures, isEmpty);
    });

    test("keeps an artist that only one source stars", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubStarredArtists("local", [
        makeArtist(id: "local:ar1", name: "Local Star"),
      ]);
      stubStarredArtists("srvA", [
        makeArtist(id: "srvA:2", name: "Server Star"),
      ]);

      final result = await library.starredArtists();

      expect(result.items.map((a) => a.id), containsAll([
        "local:ar1",
        "srvA:2",
      ]));
      expect(result.items, hasLength(2));
    });

    test("a failing server is listed and does not abort the rest", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubStarredArtists("local", [
        makeArtist(id: "local:ar1", name: "Local Star"),
      ]);
      stubStarredArtistsThrowing("srvA");

      final result = await library.starredArtists();

      expect(result.items, hasLength(1), reason: "the reachable source still renders");
      expect(result.failures, hasLength(1));
      expect(result.failures.single.serverId, "srvA");
    });

    test("limit slices the merged list", () async {
      stubRegistry(servers: [localServer], authenticated: {});
      stubStarredArtists("local", [
        makeArtist(id: "local:ar1", name: "One"),
        makeArtist(id: "local:ar2", name: "Two"),
        makeArtist(id: "local:ar3", name: "Three"),
      ]);

      final result = await library.starredArtists(limit: 2);

      expect(result.items, hasLength(2));
    });
  });

  group("randomSongs", () {
    test("uses one seed across every source", () async {
      stubRegistry(
        servers: [localServer, server("srvA"), server("srvB")],
        authenticated: {"srvA", "srvB"},
      );
      final seeds = <String>[];
      for (final id in ["local", "srvA", "srvB"]) {
        when(
          () => subsonic.getRandomSongs(
            count: any(named: "count"),
            seed: any(named: "seed"),
            serverId: id,
          ),
        ).thenAnswer((invocation) async {
          final seed = invocation.namedArguments[#seed] as String;
          final serverId = invocation.namedArguments[#serverId] as String;
          seeds.add(seed);
          // Distinct titles per source so the merge keeps all three.
          return Result.ok([
            makeSong(id: "$serverId:$seed", title: "Title-$serverId"),
          ]);
        });
      }

      final result = await library.randomSongs(count: 5, seed: "home-seed");

      expect(seeds, ["home-seed", "home-seed", "home-seed"]);
      expect(result.items, hasLength(3), reason: "one distinct song per source");
    });

    test("the same seed produces the same merged list", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubRandom("local", (seed) => [makeSong(id: "local-$seed")]);
      stubRandom("srvA", (seed) => [makeSong(id: "srvA-$seed")]);

      final first = await library.randomSongs(count: 3, seed: "stable");
      final second = await library.randomSongs(count: 3, seed: "stable");

      expect(
        first.items.map((s) => s.id).toList(),
        second.items.map((s) => s.id).toList(),
      );
    });

    test("a different seed changes the drawn songs", () async {
      stubRegistry(servers: [localServer], authenticated: {});
      stubRandom("local", (seed) => [makeSong(id: "local-$seed")]);

      final first = await library.randomSongs(count: 3, seed: "a");
      final second = await library.randomSongs(count: 3, seed: "b");

      expect(first.items.single.id, "local-a");
      expect(second.items.single.id, "local-b");
    });

    test("merges and caps at count", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubRandom("local", (seed) => [
        makeSong(id: "local-1", title: "One"),
        makeSong(id: "local-2", title: "Two"),
      ]);
      stubRandom("srvA", (seed) => [
        makeSong(id: "srvA-1", title: "One"), // duplicate of local-1
        makeSong(id: "srvA-2", title: "Different"),
      ]);

      final result = await library.randomSongs(count: 5, seed: "s");

      expect(result.items, hasLength(3), reason: "the duplicate collapses");
      expect(result.items.first.id, "local-1", reason: "local wins the dup");
    });

    test("a null seed is passed through to every source", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      final seeds = <String?>[];
      for (final id in ["local", "srvA"]) {
        when(
          () => subsonic.getRandomSongs(
            count: any(named: "count"),
            seed: any(named: "seed"),
            serverId: id,
          ),
        ).thenAnswer((invocation) async {
          seeds.add(invocation.namedArguments[#seed] as String?);
          return Result.ok([makeSong(id: "$id:1", title: "Title-$id")]);
        });
      }

      final result = await library.randomSongs(count: 5);

      expect(seeds, [null, null], reason: "the sources draw their own random");
      expect(result.items, hasLength(2));
    });
  });

  group("albums", () {
    test("collapses the same album on local and two servers to one local row", () async {
      stubRegistry(
        servers: [localServer, server("srvA"), server("srvB")],
        authenticated: {"srvA", "srvB"},
      );
      stubAlbums("local", (size) => [makeAlbum(id: "local:al1", name: "Same Album")]);
      stubAlbums("srvA", (size) => [makeAlbum(id: "srvA:11", name: "Same Album")]);
      stubAlbums("srvB", (size) => [makeAlbum(id: "srvB:12", name: "Same Album")]);

      final result = await library.albums(
        type: AlbumListType.alphabeticalByName,
        size: 10,
      );

      expect(result.items, hasLength(1));
      expect(result.items.single.id, "local:al1");
    });

    test("splits albums that carry different years", () async {
      stubRegistry(servers: [localServer], authenticated: {});
      stubAlbums("local", (size) => [
        makeAlbum(id: "local:2020", name: "Greatest", year: 2020),
        makeAlbum(id: "local:2024", name: "Greatest", year: 2024),
      ]);

      final result = await library.albums(
        type: AlbumListType.alphabeticalByName,
        size: 10,
      );

      expect(result.items, hasLength(2), reason: "different years are different albums");
    });

    test("keeps a year-less copy and a year-carrying copy as one album", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubAlbums("local", (size) => [makeAlbum(id: "local:al1", name: "No Year")]);
      stubAlbums("srvA", (size) => [
        makeAlbum(id: "srvA:5", name: "No Year", year: 2021),
      ]);

      final result = await library.albums(
        type: AlbumListType.alphabeticalByName,
        size: 10,
      );

      expect(result.items, hasLength(1), reason: "the year check needs BOTH sides");
      expect(result.items.single.id, "local:al1", reason: "local wins");
    });

    test("paging asks each source for offset+size and slices the merged list", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      final requested = <String, List<int>>{};
      List<Album> page(String prefix, int size) => [
        for (var i = 0; i < size; i++)
          makeAlbum(id: "$prefix:$i", name: "$prefix album $i"),
      ];
      stubAlbums("local", (size) => page("local", size), record: (size, offset) {
        requested.putIfAbsent("local", () => []).addAll([size, offset]);
      });
      stubAlbums("srvA", (size) => page("srvA", size), record: (size, offset) {
        requested.putIfAbsent("srvA", () => []).addAll([size, offset]);
      });

      final firstPage = await library.albums(
        type: AlbumListType.newest,
        size: 2,
        offset: 0,
      );
      final secondPage = await library.albums(
        type: AlbumListType.newest,
        size: 2,
        offset: 2,
      );

      expect(requested["local"], [2, 0, 4, 0], reason: "offset+size per source, from the start");
      expect(requested["srvA"], [2, 0, 4, 0]);
      expect(firstPage.items, hasLength(2));
      expect(secondPage.items, hasLength(2));

      final allIds = [
        ...firstPage.items.map((a) => a.id),
        ...secondPage.items.map((a) => a.id),
      ];
      expect(
        allIds.toSet(),
        hasLength(allIds.length),
        reason: "no duplicated rows across two pages",
      );
    });

    test("a failing source does not empty the page", () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      stubAlbums("local", (size) => [makeAlbum(id: "local:al1")]);
      when(
        () => subsonic.getAlbumList(
          any(),
          size: any(named: "size"),
          offset: any(named: "offset"),
          seed: any(named: "seed"),
          serverId: "srvA",
        ),
      ).thenAnswer((_) async => Result.error(Exception("down")));

      final result = await library.albums(
        type: AlbumListType.starred,
        size: 5,
      );

      expect(result.items, hasLength(1));
      expect(result.failures.single.serverId, "srvA");
    });
  });

  group("artists", () {
    test("collapses the same artist by normalized name, local wins", () async {
      stubRegistry(
        servers: [localServer, server("srvA"), server("srvB")],
        authenticated: {"srvA", "srvB"},
      );
      stubArtists("local", [makeArtist(id: "local:ar1", name: "The Artist")]);
      stubArtists("srvA", [makeArtist(id: "srvA:3", name: "the  artist")]);
      stubArtists("srvB", [makeArtist(id: "srvB:4", name: "ARTIST")]);

      final result = await library.artists();

      // "The Artist" normalizes to "the artist"; "ARTIST" is a different key.
      expect(result.items, hasLength(2));
      expect(
        result.items.first.id,
        "local:ar1",
        reason: "the local copy of the merged name wins",
      );
    });

    test("limit slices the merged list", () async {
      stubRegistry(servers: [localServer, server("srvA")], authenticated: {"srvA"});
      stubArtists("local", [
        makeArtist(id: "local:1", name: "One"),
        makeArtist(id: "local:2", name: "Two"),
      ]);
      stubArtists("srvA", [makeArtist(id: "srvA:1", name: "Srv")]);

      final result = await library.artists(limit: 2);

      expect(result.items, hasLength(2));
    });
  });

  group("fan-out budget and cooldown", () {
    /// A library with injected budgets, so the tests measure the bound in
    /// milliseconds instead of the production default.
    MultiSourceLibrary budgeted({
      Duration legBudget = const Duration(milliseconds: 300),
      Duration cooldown = const Duration(seconds: 30),
    }) => MultiSourceLibrary(
      authRepository: auth,
      subsonicRepository: subsonic,
      legBudget: legBudget,
      unreachableCooldown: cooldown,
    );

    test(
      "a source that never answers is a failure within the budget and the "
      "local items still render",
      () async {
        stubRegistry(
          servers: [localServer, server("srvDead")],
          authenticated: {"srvDead"},
        );
        stubStarred("local", [makeSong(id: "local:s1")]);
        // the dead source's leg never completes: only the budget can end it
        final never = Completer<Result<Iterable<Song>>>();
        when(
          () => subsonic.getStarredSongs(serverId: "srvDead"),
        ).thenAnswer((_) => never.future);

        const budget = Duration(milliseconds: 300);
        final lib = budgeted(legBudget: budget);
        final sw = Stopwatch()..start();
        final result = await lib.starredSongs();
        sw.stop();

        expect(
          result.items.map((s) => s.id),
          ["local:s1"],
          reason: "the live source still renders",
        );
        expect(result.failures, hasLength(1));
        expect(result.failures.single.serverId, "srvDead");
        expect(result.failures.single.error, isA<TimeoutException>());
        expect(
          sw.elapsed,
          lessThan(budget * 3),
          reason: "the wall time stays under budget x a small factor",
        );
      },
    );

    test(
      "a source that answers late but inside the budget has its items merged",
      () async {
        stubRegistry(
          servers: [localServer, server("srvLate")],
          authenticated: {"srvLate"},
        );
        stubStarred("local", [makeSong(id: "local:s1")]);
        when(() => subsonic.getStarredSongs(serverId: "srvLate")).thenAnswer(
          (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 150));
            return Result.ok([makeSong(id: "srvLate:s2", title: "Late")]);
          },
        );

        final lib = budgeted(legBudget: const Duration(seconds: 2));
        final result = await lib.starredSongs();

        expect(
          result.items.map((s) => s.id),
          containsAll(["local:s1", "srvLate:s2"]),
          reason: "the late answer lands inside the budget and merges",
        );
        expect(result.failures, isEmpty);
      },
    );

    test(
      "the legs run concurrently: two slow sources overlap instead of summing",
      () async {
        stubRegistry(
          servers: [localServer, server("srvA")],
          authenticated: {"srvA"},
        );
        when(() => subsonic.getStarredSongs(serverId: "local")).thenAnswer(
          (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return Result.ok([makeSong(id: "local:s1")]);
          },
        );
        when(() => subsonic.getStarredSongs(serverId: "srvA")).thenAnswer(
          (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            // a distinct title: _songKey dedupes by title/artist/album/duration,
            // and with the defaults both songs would collapse into one
            return Result.ok([makeSong(id: "srvA:s2", title: "Remote")]);
          },
        );

        final lib = budgeted(legBudget: const Duration(seconds: 2));
        final sw = Stopwatch()..start();
        final result = await lib.starredSongs();
        sw.stop();

        expect(result.items, hasLength(2));
        expect(
          sw.elapsed,
          lessThan(const Duration(milliseconds: 320)),
          reason: "two 200 ms legs overlap; sequential would take ~400 ms",
        );
      },
    );

    test(
      "the merged order is identical whether the slow leg is local or remote",
      () async {
        Future<List<String>> mergedIds({
          required Duration localDelay,
          required Duration remoteDelay,
        }) async {
          final a = MockAuthRepository();
          final s = MockSubsonicRepository();
          final lib = MultiSourceLibrary(
            authRepository: a,
            subsonicRepository: s,
            legBudget: const Duration(seconds: 2),
          );
          when(() => a.servers).thenReturn([localServer, server("srvA")]);
          when(() => a.isServerAuthenticated(any())).thenReturn(true);
          when(() => s.getStarredSongs(serverId: "local")).thenAnswer(
            (_) async {
              await Future<void>.delayed(localDelay);
              return Result.ok([
                makeSong(id: "local:s1", title: "One"),
                makeSong(id: "local:s2", title: "Two"),
              ]);
            },
          );
          when(() => s.getStarredSongs(serverId: "srvA")).thenAnswer(
            (_) async {
              await Future<void>.delayed(remoteDelay);
              return Result.ok([
                makeSong(id: "srvA:s3", title: "Three"),
                makeSong(id: "srvA:s4", title: "Four"),
              ]);
            },
          );
          final result = await lib.starredSongs();
          return result.items.map((song) => song.id).toList();
        }

        final slowLocal = await mergedIds(
          localDelay: const Duration(milliseconds: 200),
          remoteDelay: Duration.zero,
        );
        final slowRemote = await mergedIds(
          localDelay: Duration.zero,
          remoteDelay: const Duration(milliseconds: 200),
        );

        expect(
          slowLocal,
          slowRemote,
          reason: "the merge follows the registry order, not the settle order",
        );
        expect(
          slowLocal,
          ["local:s1", "srvA:s3", "local:s2", "srvA:s4"],
          reason: "round-robin over the sources, local first",
        );
      },
    );

    test(
      "a second read within the cooldown skips the dead host and still "
      "reports the failure",
      () async {
        stubRegistry(
          servers: [localServer, server("srvDead")],
          authenticated: {"srvDead"},
        );
        stubStarred("local", [makeSong(id: "local:s1")]);
        final never = Completer<Result<Iterable<Song>>>();
        when(
          () => subsonic.getStarredSongs(serverId: "srvDead"),
        ).thenAnswer((_) => never.future);

        final lib = budgeted(
          legBudget: const Duration(milliseconds: 300),
          cooldown: const Duration(seconds: 30),
        );

        final first = await lib.starredSongs();
        expect(first.failures.single.serverId, "srvDead");

        // the next section load in the same home load: the verdict is cached,
        // so the dead host is not contacted again and no budget is paid
        final sw = Stopwatch()..start();
        final second = await lib.starredSongs();
        sw.stop();

        expect(second.items.map((s) => s.id), ["local:s1"]);
        expect(second.failures.single.serverId, "srvDead");
        expect(second.failures.single.error, isA<TimeoutException>());
        expect(
          sw.elapsed,
          lessThan(const Duration(milliseconds: 100)),
          reason: "the cached verdict skips the budget entirely",
        );
        verify(() => subsonic.getStarredSongs(serverId: "srvDead")).called(1);
      },
    );

    test(
      "an expired verdict is retried and a successful read clears it",
      () async {
        stubRegistry(
          servers: [localServer, server("srvDead")],
          authenticated: {"srvDead"},
        );
        stubStarred("local", [makeSong(id: "local:s1")]);
        final never = Completer<Result<Iterable<Song>>>();
        var alive = false;
        when(() => subsonic.getStarredSongs(serverId: "srvDead")).thenAnswer((
          _,
        ) {
          if (!alive) return never.future;
          return Future.value(
            Result.ok([makeSong(id: "srvDead:s9", title: "Back")]),
          );
        });

        final lib = budgeted(
          legBudget: const Duration(milliseconds: 200),
          cooldown: const Duration(milliseconds: 100),
        );

        await lib.starredSongs(); // the verdict is set
        await Future<void>.delayed(const Duration(milliseconds: 150)); // it expires
        alive = true; // the server came back

        final result = await lib.starredSongs();

        expect(
          result.items.map((s) => s.id),
          containsAll(["local:s1", "srvDead:s9"]),
        );
        expect(result.failures, isEmpty);
        verify(() => subsonic.getStarredSongs(serverId: "srvDead")).called(2);
      },
    );

    test("clearUnreachableVerdicts forces an immediate retry", () async {
      stubRegistry(
        servers: [localServer, server("srvDead")],
        authenticated: {"srvDead"},
      );
      stubStarred("local", [makeSong(id: "local:s1")]);
      final never = Completer<Result<Iterable<Song>>>();
      var alive = false;
      // a manual counter: mocktail marks calls as verified, so two verifies
      // on the same matcher would not see the cumulative count
      var deadCalls = 0;
      when(() => subsonic.getStarredSongs(serverId: "srvDead")).thenAnswer((
        _,
      ) {
        deadCalls++;
        if (!alive) return never.future;
        return Future.value(
          Result.ok([makeSong(id: "srvDead:s9", title: "Back")]),
        );
      });

      final lib = budgeted(
        legBudget: const Duration(milliseconds: 200),
        cooldown: const Duration(seconds: 30), // would normally skip
      );

      await lib.starredSongs(); // the verdict is set, cooldown fresh
      expect(deadCalls, 1);
      alive = true;
      final skipped = await lib.starredSongs();
      expect(
        skipped.failures,
        hasLength(1),
        reason: "within the cooldown the dead verdict is reported",
      );
      expect(
        deadCalls,
        1,
        reason: "within the cooldown the dead host is not contacted again",
      );

      lib.clearUnreachableVerdicts(); // what refreshAll/onResumed do
      final retried = await lib.starredSongs();
      expect(
        deadCalls,
        2,
        reason: "a cleared verdict forces an immediate retry",
      );
      expect(
        retried.items.map((s) => s.id),
        containsAll(["local:s1", "srvDead:s9"]),
      );
      expect(retried.failures, isEmpty);
    });
  });
}