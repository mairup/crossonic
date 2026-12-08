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
import 'package:crossonic/data/repositories/linking/song_authority.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/converters/date_converter.dart'
    as dbdate;
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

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

/// The merged display path with the song authority wired in: a synced (linked)
/// local row renders as the server's item — its id, metadata and star state
/// come from the server view — while an unlinked local row stays a custom
/// song of its own. Without the wiring the merge is plain local-wins.
void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(<Song>[]);
  });

  late MockAuthRepository auth;
  late MockSubsonicRepository subsonic;
  late db.Database database;
  late MultiSourceLibrary library;

  setUp(() {
    auth = MockAuthRepository();
    subsonic = MockSubsonicRepository();
    database = db.Database(NativeDatabase.memory());
    final favorites = FavoritesRepository(
      auth: auth,
      subsonic: MockSubsonicService(),
      database: database,
    );
    final songs = SongRepository(db: database, favorites: favorites);
    library = MultiSourceLibrary(
      authRepository: auth,
      subsonicRepository: subsonic,
      songAuthority: SongAuthority(
        database: database,
        links: SongLinkRepository(database: database),
        songs: songs,
      ),
    );
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
  });

  tearDown(() async {
    await database.close();
  });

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

  /// An indexed `local_songs` row: the link table's foreign key requires it
  /// before a song can be linked.
  Future<void> seedLocalRow({required String uuid, String path = 'A/01 - T.mp3'}) =>
      database.managers.localSongsTable.create(
        (o) => o(
          uuid: uuid,
          path: path,
          lastModified: DateTime.now(),
          scannedAt: DateTime.now(),
        ),
      );

  /// The server song cached in `song`, the way a sync stores it: the row the
  /// authority substitutes for a linked local entry.
  Future<void> seedServerSong({
    required String id,
    required String title,
    String artist = "Artist",
    String albumName = "Album",
    int? year = 2020,
  }) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: '',
      title: title,
      displayArtist: artist,
      albumId: const Value('alb1'),
      albumName: Value(albumName),
      durationMs: const Value(60000),
      discNr: const Value(1),
      releaseDate: Value(year != null ? dbdate.Date(year: year, month: 1, day: 1) : null),
      updated: DateTime.now(),
    ),
  );

  test(
    "a synced local row renders as the server's item in the merged starred list",
    () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      await seedServerSong(id: "srvA:9", title: "Server Title");
      await seedLocalRow(uuid: "s1");
      await SongLinkRepository(
        database: database,
      ).linkExact(localUuid: "s1", serverConfigId: "srvA", serverSongId: "9");
      // the same recording on both legs: the merge dedupes to the local row,
      // and the authority swaps it for the stored server row
      stubStarred("local", [makeSong(id: "local:s1", title: "Server Title")]);
      stubStarred("srvA", [makeSong(id: "srvA:9", title: "Server Title")]);

      final result = await library.starredSongs();

      expect(result.items, hasLength(1), reason: "no second copy");
      expect(result.items.single.id, "srvA:9");
      expect(result.items.single.title, "Server Title");
      expect(result.failures, isEmpty);
    },
  );

  test("an unlinked local row stays its own custom song", () async {
    stubRegistry(
      servers: [localServer, server("srvA")],
      authenticated: {"srvA"},
    );
    // no link, no stored row: the local song is a custom user file
    stubStarred("local", [makeSong(id: "local:s2", title: "Custom Song")]);
    stubStarred("srvA", []);

    final result = await library.starredSongs();

    expect(result.items, hasLength(1));
    expect(result.items.single.id, "local:s2");
    expect(result.items.single.title, "Custom Song");
  });

  test(
    "a linked local row is dropped when its server entry is in the list",
    () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      await seedServerSong(id: "srvA:9", title: "Server Title");
      await seedLocalRow(uuid: "s1");
      await SongLinkRepository(
        database: database,
      ).linkExact(localUuid: "s1", serverConfigId: "srvA", serverSongId: "9");
      // different metadata on the two legs: the match-key merge keeps both,
      // and the authority drops the local duplicate of the server entry
      stubStarred("local", [makeSong(id: "local:s1", title: "Local Variant")]);
      stubStarred("srvA", [makeSong(id: "srvA:9", title: "Server Title")]);

      final result = await library.starredSongs();

      expect(result.items, hasLength(1), reason: "no second copy");
      expect(result.items.single.id, "srvA:9");
    },
  );

  test("randomSongs applies the authority over the merged page", () async {
    stubRegistry(
      servers: [localServer, server("srvA")],
      authenticated: {"srvA"},
    );
    await seedServerSong(id: "srvA:9", title: "Server Title");
    await seedLocalRow(uuid: "s1");
    await SongLinkRepository(
      database: database,
    ).linkExact(localUuid: "s1", serverConfigId: "srvA", serverSongId: "9");
    when(
      () => subsonic.getRandomSongs(
        count: any(named: "count"),
        seed: any(named: "seed"),
        serverId: "local",
      ),
    ).thenAnswer(
      (_) async => Result.ok([makeSong(id: "local:s1", title: "Server Title")]),
    );
    when(
      () => subsonic.getRandomSongs(
        count: any(named: "count"),
        seed: any(named: "seed"),
        serverId: "srvA",
      ),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));

    final result = await library.randomSongs(count: 10, seed: "seed");

    expect(result.items, hasLength(1));
    expect(result.items.single.id, "srvA:9");
  });

  test(
    "a linked local row whose server metadata is not cached stays local offline",
    () async {
      stubRegistry(
        servers: [localServer, server("srvA")],
        authenticated: {"srvA"},
      );
      // a link without a stored server row: the server leg is unreachable, so
      // the local entry is the only renderable copy and stays
      await seedLocalRow(uuid: "s1");
      await SongLinkRepository(
        database: database,
      ).linkExact(localUuid: "s1", serverConfigId: "srvA", serverSongId: "9");
      stubStarred("local", [makeSong(id: "local:s1", title: "Offline Title")]);
      stubStarred("srvA", []);

      final result = await library.starredSongs();

      expect(result.items, hasLength(1));
      expect(result.items.single.id, "local:s1");
      expect(result.items.single.title, "Offline Title");
    },
  );
}