/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/auth_state.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/services/database/converters/artist_ref_list_converter.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_info.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSubsonicService extends Mock implements SubsonicService {}

class InMemoryEncryptedStorage implements EncryptedStorage {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> delete(String key) async => _values.remove(key);

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

/// The registry keeps every server's auth state and features under
/// per-server keys, so adding a server must not touch another server's
/// login, and removing one must erase only its own persisted state.
/// The local library is always entry #1, so real-server assertions here work
/// on the servers a user can log into (see local_source_registry_test.dart
/// for the local entry's own contract).
void main() {
  late db.Database database;
  late KeyValueRepository keyValue;
  late InMemoryEncryptedStorage storage;
  late MockSubsonicService subsonic;

  setUpAll(() {
    registerFallbackValue(
      Connection(baseUri: Uri(), auth: EmptyAuth(), supportsPost: false),
    );
  });

  ServerInfo serverInfo() => ServerInfo(
    serverVersion: "1.0.0",
    isOpenSubsonic: true,
    subsonicVersion: "1.16.1",
    type: "navidrome",
    isCrossonic: false,
    crossonicVersion: null,
  );

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    storage = InMemoryEncryptedStorage();
    subsonic = MockSubsonicService();
  });

  tearDown(() async {
    await database.close();
  });

  AuthRepository buildRepository() => AuthRepository(
    openSubsonicService: subsonic,
    keyValueRepository: keyValue,
    database: database,
    storage: storage,
  );

  void stubServer(String uri) {
    when(() => subsonic.fetchServerInfo(Uri.parse(uri)))
        .thenAnswer((_) async => Result.ok(serverInfo()));
    when(() => subsonic.ping(any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => subsonic.getOpenSubsonicExtensions(any()))
        .thenAnswer((_) async => const Result.ok(<Never>[]));
  }

  AuthStateToken token() => AuthStateToken(username: "user", password: "pass");

  /// The servers a user registered: the local library entry is excluded.
  List<String> realIds(AuthRepository repo) =>
      repo.servers.where((s) => !s.isLocal).map((s) => s.id).toList();

  group("legacy migration", () {
    test(
      "moves a single server and its auth/features into the registry",
      () async {
        const legacyUri = "https://legacy.example.com";
        stubServer(legacyUri);
        await keyValue.store("server_uri", legacyUri);
        final features = ServerFeatures(
          isOpenSubsonic: true,
          supportsTokenAuth: true,
          loadedExtensions: true,
          formPost: {1},
        );
        await keyValue.store("server_features", features);
        await token().persist(storage);

        final repo = buildRepository();
        await repo.loadState();

        expect(realIds(repo), hasLength(1));
        expect(repo.servers.first.isLocal, isTrue);
        final server = repo.servers.firstWhere((s) => !s.isLocal);
        expect(server.uri, Uri.parse(legacyUri));
        expect(server.label, "legacy.example.com");
        expect(repo.activeServerId, server.id);
        expect(repo.isAuthenticated, isTrue);
        expect(repo.isServerAuthenticated(server.id), isTrue);
        expect(repo.serverUri, Uri.parse(legacyUri));

        expect(await keyValue.loadString("server_uri"), isNull);
        expect(
          await keyValue.loadObject("server_features", ServerFeatures.fromJson),
          isNull,
        );
        expect(await storage.read("auth_state"), isNull);
        expect(await storage.read("auth_state_${server.id}"), isNotNull);

        final reloaded = buildRepository();
        await reloaded.loadState();
        expect(realIds(reloaded), hasLength(1));
        expect(
          reloaded.isServerAuthenticated(reloaded.activeServerId!),
          isTrue,
        );
      },
    );

    test("migrates all unscoped database rows into the legacy server with FK enforcement on", () async {
      const legacyUri = "https://legacy.example.com";
      stubServer(legacyUri);
      await keyValue.store("server_uri", legacyUri);
      await token().persist(storage);

      await database.customStatement("PRAGMA foreign_keys = ON");
      final now = DateTime.utc(2026, 1, 1);

      await database.managers.songTable.create(
        (o) => o(
          id: "s1",
          coverId: "cv1",
          title: "Song 1",
          displayArtist: "Artist 1",
          albumId: const Value("alb1"),
          albumName: const Value("Album 1"),
          artists: Value([ArtistRef(id: "art1", name: "Artist 1")]),
          updated: now,
        ),
      );
      await database.managers.playlistTable.create(
        (o) => o(
          id: "pl1",
          name: "Offline List",
          created: now,
          changed: now,
          durationMs: 120000,
          songCount: 1,
          coverArt: const Value("plcv1"),
          download: const Value(true),
        ),
      );
      await database.managers.playlistSongTable.create(
        (o) => o(playlistId: "pl1", songId: "s1", index: 0),
      );
      await database.managers.favoritesTable.create(
        (o) => o(id: "s1", type: FavoriteType.song.name, starred: now),
      );
      await database.managers.queueTable.create(
        (o) => o(id: "q1", name: "Default"),
      );
      await database.managers.queueSongTable.create(
        (o) => o(queueId: "q1", index: 0, songId: "s1"),
      );
      await database.managers.priorityQueueSongTable.create(
        (o) => o(index: 0, songId: "s1"),
      );
      await database.managers.songDownloadTable.create(
        (o) => o(songId: "s1", added: now),
      );
      await database.managers.collectionDownloadTable.create(
        (o) => o(id: "alb1", type: "album", added: now),
      );
      await database.managers.scrobbleTable.create(
        (o) => o(songId: "s1", startTime: now, listenDurationMs: 30000),
      );
      await database.managers.localSongsTable.create(
        (o) => o(
          uuid: "local-uuid-1",
          path: "Artist/Album/01.mp3",
          lastModified: now,
          scannedAt: now,
          serverSongId: const Value("s1"),
        ),
      );
      await database.managers.downloadTask.create(
        (o) => o(
          taskId: "s1",
          type: "record",
          object: jsonEncode({
            "taskId": "s1",
            "task": {"taskId": "s1", "url": "https://example/s1"},
          }),
          group: const Value("song_download"),
          status: const Value("complete"),
          updated: now,
        ),
      );

      final repo = buildRepository();
      await repo.loadState();
      final serverId = repo.servers.firstWhere((s) => !s.isLocal).id;

      final songs = await database.select(database.songTable).get();
      expect(songs.map((s) => s.id), ["$serverId:s1"]);
      expect(songs.single.coverId, "$serverId:cv1");
      expect(songs.single.albumId, "$serverId:alb1");
      expect(songs.single.artists.single.id, "$serverId:art1");

      final playlists = await database.select(database.playlistTable).get();
      expect(playlists.single.id, "$serverId:pl1");
      expect(playlists.single.coverArt, "$serverId:plcv1");
      expect(playlists.single.download, isTrue);

      final ps = await database.select(database.playlistSongTable).get();
      expect(ps.single.playlistId, "$serverId:pl1");
      expect(ps.single.songId, "$serverId:s1");

      final favs = await database.select(database.favoritesTable).get();
      expect(favs.single.id, "$serverId:s1");

      final qs = await database.select(database.queueSongTable).get();
      expect(qs.single.songId, "$serverId:s1");

      final pqs = await database.select(database.priorityQueueSongTable).get();
      expect(pqs.single.songId, "$serverId:s1");

      final sd = await database.select(database.songDownloadTable).get();
      expect(sd.single.songId, "$serverId:s1");

      final cd = await database.select(database.collectionDownloadTable).get();
      expect(cd.single.id, "$serverId:alb1");

      final sc = await database.select(database.scrobbleTable).get();
      expect(sc.single.songId, "$serverId:s1");

      final ls = await database.select(database.localSongsTable).get();
      expect(ls.single.serverSongId, "$serverId:s1");

      final dt = await database.select(database.downloadTask).get();
      expect(dt.single.taskId, "$serverId:s1");
      final decoded = jsonDecode(dt.single.object) as Map<String, dynamic>;
      expect(decoded["taskId"], "$serverId:s1");
      expect(
        (decoded["task"] as Map<String, dynamic>)["taskId"],
        "$serverId:s1",
      );
    });

    test("loadState completes partial-upgrade unscoped rows and skips local:/duplicates", () async {
      const uri = "https://one.example.com";
      stubServer(uri);
      final config = ServerConfig(
        id: "srv1",
        label: "one.example.com",
        uri: Uri.parse(uri),
      );
      await keyValue.store("server_configs", [config]);
      await keyValue.store("active_server_id", "srv1");
      await token().persistFor(storage, "srv1");

      await database.customStatement("PRAGMA foreign_keys = ON");
      final now = DateTime.utc(2026, 1, 1);

      // Unscoped song + playlist + scoped playlist already populated
      await database.managers.songTable.create(
        (o) => o(
          id: "s1",
          coverId: "cv1",
          title: "Song 1",
          displayArtist: "Artist 1",
          updated: now,
        ),
      );
      await database.managers.songTable.create(
        (o) => o(
          id: "local:uuid-local",
          coverId: "",
          title: "Local Track",
          displayArtist: "Local Artist",
          updated: now,
        ),
      );
      await database.managers.playlistTable.create(
        (o) => o(
          id: "srv1:pl1",
          name: "Scoped Playlist",
          created: now,
          changed: now,
          durationMs: 1000,
          songCount: 1,
          download: const Value(true),
        ),
      );
      // Playlist whose playlistId is scoped (srv1:pl1) while songId remained unscoped
      await database.managers.playlistSongTable.create(
        (o) => o(playlistId: "srv1:pl1", songId: "s1", index: 0),
      );
      // Unscoped playlist whose scoped target already has a row
      await database.managers.playlistTable.create(
        (o) => o(
          id: "pl1",
          name: "Old Unscoped Playlist",
          created: now,
          changed: now,
          durationMs: 1000,
          songCount: 1,
          download: const Value(true),
        ),
      );
      await database.managers.playlistSongTable.create(
        (o) => o(playlistId: "pl1", songId: "s1", index: 0),
      );
      await database.managers.favoritesTable.create(
        (o) => o(
          id: "local:uuid-local",
          type: FavoriteType.song.name,
          starred: now,
        ),
      );

      final repo = buildRepository();
      await repo.loadState();

      final ps = await database.select(database.playlistSongTable).get();
      expect(ps, hasLength(1));
      expect(ps.single.playlistId, "srv1:pl1");
      expect(ps.single.songId, "srv1:s1");

      final favs = await database.select(database.favoritesTable).get();
      expect(favs.single.id, "local:uuid-local");

      final songs = await database.select(database.songTable).get();
      expect(songs.map((s) => s.id).toSet(), {"srv1:s1", "local:uuid-local"});
    });
  });

  group("addServer", () {
    test(
      "adding a second server keeps the first server's auth state",
      () async {
        stubServer("https://one.example.com");
        stubServer("https://two.example.com");
        final repo = buildRepository();
        await repo.loadState();

        await repo.connect(Uri.parse("https://one.example.com"));
        await repo.loginUsernamePassword("user", "pass");
        final firstId = repo.activeServerId!;
        expect(repo.isServerAuthenticated(firstId), isTrue);

        await repo.connect(Uri.parse("https://two.example.com"));
        final secondId = repo.activeServerId!;

        expect(realIds(repo), hasLength(2));
        expect(repo.servers.first.isLocal, isTrue);
        expect(secondId, isNot(firstId));
        expect(repo.isServerAuthenticated(firstId), isTrue);
        expect(repo.isServerAuthenticated(secondId), isFalse);
        expect(repo.isAuthenticated, isFalse);
      },
    );

    test("connectionFor returns each server's own base uri and auth", () async {
      stubServer("https://one.example.com");
      stubServer("https://two.example.com");
      final repo = buildRepository();
      await repo.loadState();

      await repo.connect(Uri.parse("https://one.example.com"));
      await repo.loginUsernamePassword("alice", "secret");
      final firstId = repo.activeServerId!;

      await repo.connect(Uri.parse("https://two.example.com"));
      await repo.loginUsernamePassword("bob", "hunter2");
      final secondId = repo.activeServerId!;

      final firstCon = repo.connectionFor(firstId);
      expect(firstCon.baseUri, Uri.parse("https://one.example.com"));
      expect((firstCon.auth as AuthStateToken).username, "alice");

      final secondCon = repo.connectionFor(secondId);
      expect(secondCon.baseUri, Uri.parse("https://two.example.com"));
      expect((secondCon.auth as AuthStateToken).username, "bob");
    });

    test(
      "connecting a registered uri activates it instead of duplicating it",
      () async {
        stubServer("https://one.example.com");
        stubServer("https://two.example.com");
        final repo = buildRepository();
        await repo.loadState();

        await repo.connect(Uri.parse("https://one.example.com"));
        await repo.loginUsernamePassword("alice", "secret");
        final firstId = repo.activeServerId!;

        await repo.connect(Uri.parse("https://two.example.com"));
        await repo.connect(Uri.parse("https://one.example.com"));

        expect(realIds(repo), hasLength(2));
        expect(repo.activeServerId, firstId);
        expect(repo.isAuthenticated, isTrue);
      },
    );
  });

  group("removeServer", () {
    test("deletes persisted state and activates a remaining server", () async {
      stubServer("https://one.example.com");
      stubServer("https://two.example.com");
      final repo = buildRepository();
      await repo.loadState();

      await repo.connect(Uri.parse("https://one.example.com"));
      await repo.loginUsernamePassword("alice", "secret");
      final firstId = repo.activeServerId!;

      await repo.connect(Uri.parse("https://two.example.com"));
      await repo.loginUsernamePassword("bob", "hunter2");
      final secondId = repo.activeServerId!;

      await repo.removeServer(secondId);

      expect(repo.activeServerId, firstId);
      expect(realIds(repo), [firstId]);
      expect(repo.isAuthenticated, isTrue);
      expect(await storage.read("auth_state_$secondId"), isNull);

      final reloaded = buildRepository();
      await reloaded.loadState();
      expect(realIds(reloaded), [firstId]);
      expect(reloaded.isServerAuthenticated(firstId), isTrue);
      expect(await storage.read("auth_state_$secondId"), isNull);
    });
  });

  group("setActiveServer", () {
    test("switches con to the other server's connection", () async {
      stubServer("https://one.example.com");
      stubServer("https://two.example.com");
      final repo = buildRepository();
      await repo.loadState();

      await repo.connect(Uri.parse("https://one.example.com"));
      await repo.loginUsernamePassword("alice", "secret");
      final firstId = repo.activeServerId!;

      await repo.connect(Uri.parse("https://two.example.com"));
      await repo.loginUsernamePassword("bob", "hunter2");

      await repo.setActiveServer(firstId);

      expect(repo.activeServerId, firstId);
      expect(repo.con.baseUri, Uri.parse("https://one.example.com"));
      expect((repo.con.auth as AuthStateToken).username, "alice");
    });
  });

  group("writeTargetServerId", () {
    test("returns the given item server when one is named", () async {
      stubServer("https://one.example.com");
      final repo = buildRepository();
      await repo.loadState();
      await repo.connect(Uri.parse("https://one.example.com"));
      await repo.loginUsernamePassword("alice", "secret");

      // the source of the selected item always wins
      expect(repo.writeTargetServerId("item-server"), "item-server");
    });

    test("falls back to the first authenticated real server, not the active one", () async {
      stubServer("https://one.example.com");
      stubServer("https://two.example.com");
      final repo = buildRepository();
      await repo.loadState();

      await repo.connect(Uri.parse("https://one.example.com"));
      await repo.loginUsernamePassword("alice", "secret");
      final firstId = repo.activeServerId!;

      await repo.connect(Uri.parse("https://two.example.com"));
      await repo.loginUsernamePassword("bob", "hunter2");
      // the second server is now the active one…
      expect(repo.activeServerId, isNot(firstId));

      // …but the write target is still the first authenticated real server
      expect(repo.writeTargetServerId(), firstId);
    });

    test("falls back to local when the only server is not signed in", () async {
      stubServer("https://one.example.com");
      final repo = buildRepository();
      await repo.loadState();
      await repo.connect(Uri.parse("https://one.example.com"));
      // registered and active, but never signed in

      expect(repo.writeTargetServerId(), AuthRepository.localServerId);
    });

    test("returns local on a fresh install with no real server", () async {
      final repo = buildRepository();
      await repo.loadState();

      expect(repo.writeTargetServerId(), AuthRepository.localServerId);
    });
  });
}
