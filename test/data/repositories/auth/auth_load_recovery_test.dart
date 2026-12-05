/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/auth_state.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_info.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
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

Map<String, Object> serverEntry(String id, String host) => {
      "id": id,
      "label": host,
      "uri": "https://$host",
      "local": false,
    };

/// The startup contract of [AuthRepository.loadState]: it reads state, it
/// never deletes it. A stale active-server pointer, a malformed registry
/// entry or a corrupt auth blob degrades that one server — the rest of the
/// registry and every cached row survive, and startup continues.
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

  void stubServer(String host) {
    when(() => subsonic.fetchServerInfo(Uri.parse("https://$host")))
        .thenAnswer((_) async => Result.ok(serverInfo()));
    when(() => subsonic.ping(any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => subsonic.getOpenSubsonicExtensions(any()))
        .thenAnswer((_) async => const Result.ok(<Never>[]));
  }

  test("an active id pointing at a removed server falls back without deleting", () async {
    stubServer("a.example");
    await keyValue.store("server_configs", [serverEntry("srv-a", "a.example")]);
    // the saved active server is gone from the registry
    await keyValue.store("active_server_id", "srv-gone");
    // cached rows scoped to the remaining server
    await database.managers.songTable.create(
      (o) => o(
        id: "srv-a:song1",
        coverId: "cover-1",
        title: "Song 1",
        displayArtist: "Artist",
        updated: DateTime.now(),
      ),
    );

    final repo = buildRepository();
    await repo.loadState();

    // re-resolved to the first usable server, no crash, no logout wipe
    expect(repo.activeServerId, "srv-a");
    expect(repo.servers.where((s) => s.id == "srv-a"), isNotEmpty);
    final rows =
        await database.managers.songTable.filter((f) => f.id("srv-a:song1")).get();
    expect(rows, isNotEmpty);
  });

  test("a malformed server config entry is dropped and the rest load", () async {
    stubServer("a.example");
    stubServer("b.example");
    await keyValue.store("server_configs", [
      serverEntry("srv-a", "a.example"),
      // missing label/uri and a non-string id: ServerConfig.fromJson throws
      {"id": 123},
      serverEntry("srv-b", "b.example"),
    ]);

    final repo = buildRepository();
    await repo.loadState();

    final ids = repo.servers.map((s) => s.id).toList();
    // the malformed entry is gone, the valid ones (plus the always-present
    // local source) survived
    expect(ids, hasLength(3));
    expect(ids, containsAll(["srv-a", "srv-b"]));
    expect(repo.activeServerId, "srv-a");
  });

  test("a corrupt auth state makes that server logged out, the rest load", () async {
    stubServer("a.example");
    stubServer("b.example");
    await keyValue.store("server_configs", [
      serverEntry("srv-a", "a.example"),
      serverEntry("srv-b", "b.example"),
    ]);
    // srv-a's stored blob is not decodable, srv-b's is a valid token state
    await storage.write("auth_state_srv-a", "this is not json");
    await AuthStateToken(username: "user", password: "pass")
        .persistFor(storage, "srv-b");

    final repo = buildRepository();
    await repo.loadState();

    expect(repo.isServerAuthenticated("srv-a"), isFalse);
    expect(repo.isServerAuthenticated("srv-b"), isTrue);
    // nothing was deleted: srv-b's state survived the failed sibling load
    expect(await storage.read("auth_state_srv-b"), isNotNull);
  });

  test("server configs that are not a list are ignored, not fatal", () async {
    await keyValue.store("server_configs", {"broken": true});

    final repo = buildRepository();
    await repo.loadState();

    // falls through to the local source instead of throwing
    expect(repo.servers, hasLength(1));
    expect(repo.servers.first.isLocal, isTrue);
    expect(repo.activeServerId, AuthRepository.localServerId);
  });

  test("a fresh install registers the local source and stays logged out", () async {
    final repo = buildRepository();
    await repo.loadState();

    expect(repo.servers, hasLength(1));
    expect(repo.servers.first.isLocal, isTrue);
    expect(repo.activeServerId, AuthRepository.localServerId);
    expect(repo.isAuthenticated, isFalse);
  });

  test("features that fail to parse are dropped with the server staying usable", () async {
    stubServer("a.example");
    await keyValue.store("server_configs", [serverEntry("srv-a", "a.example")]);
    // the features blob has a wrong-typed value: ServerFeatures.fromJson throws
    await keyValue.store("server_features_srv-a", {"isOpenSubsonic": "yes"});

    final repo = buildRepository();
    await repo.loadState();

    expect(repo.activeServerId, "srv-a");
    // the server survived with default features instead of killing startup
    expect(repo.featuresFor("srv-a"), isA<ServerFeatures>());
  });
}