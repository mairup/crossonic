/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic users).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/auth_state.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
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

/// The local library is registry entry #1: it is registered on every start,
/// needs no login, keeps its place when servers are added or removed, and is
/// never deleted. The auth guard still requires a real server, so the local
/// source alone does not count as a signed-in server.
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

  ServerInfo serverInfo() => ServerInfo(
    serverVersion: "1.0.0",
    isOpenSubsonic: true,
    subsonicVersion: "1.16.1",
    type: "navidrome",
    isCrossonic: false,
    crossonicVersion: null,
  );

  void stubServer(String uri) {
    when(() => subsonic.fetchServerInfo(Uri.parse(uri)))
        .thenAnswer((_) async => Result.ok(serverInfo()));
    when(() => subsonic.ping(any()))
        .thenAnswer((_) async => const Result.ok(null));
    when(() => subsonic.getOpenSubsonicExtensions(any()))
        .thenAnswer((_) async => const Result.ok(<Never>[]));
  }

  ServerConfig? localOf(AuthRepository repo) {
    for (final server in repo.servers) {
      if (server.isLocal) return server;
    }
    return null;
  }

  group("registration", () {
    test(
      "a first run registers the local library as entry #1 and stays usable",
      () async {
        final repo = buildRepository();
        await repo.loadState();

        expect(repo.servers.first.isLocal, isTrue);
        final local = localOf(repo)!;
        expect(local.id, AuthRepository.localServerId);
        expect(local.label, "Local library");
        expect(local.uri, AuthRepository.localServerUri);
        expect(repo.activeServerId, AuthRepository.localServerId);
        expect(repo.serverUri, AuthRepository.localServerUri);
        expect(repo.hasServer, isFalse);

        final persisted = await keyValue.loadObjectList(
          "server_configs",
          ServerConfig.fromJson,
        );
        expect(persisted!.first.isLocal, isTrue);

        final reloaded = buildRepository();
        await reloaded.loadState();
        expect(
          reloaded.servers.where((s) => s.isLocal),
          hasLength(1),
        );
        expect(reloaded.servers.first.isLocal, isTrue);
      },
    );

    test(
      "adding a real server keeps the local library first and makes the server active",
      () async {
        stubServer("https://one.example.com");
        final repo = buildRepository();
        await repo.loadState();

        await repo.connect(Uri.parse("https://one.example.com"));

        expect(repo.servers.first.isLocal, isTrue);
        expect(repo.servers.where((s) => s.isLocal), hasLength(1));
        expect(repo.activeServerId, isNot(AuthRepository.localServerId));
        expect(repo.hasServer, isTrue);
      },
    );

    test(
      "removing a server keeps the local library, removing the local library is refused",
      () async {
        stubServer("https://one.example.com");
        final repo = buildRepository();
        await repo.loadState();
        await repo.connect(Uri.parse("https://one.example.com"));
        final realId = repo.activeServerId!;

        await repo.removeServer(AuthRepository.localServerId);
        expect(localOf(repo), isNotNull);
        expect(repo.servers.where((s) => s.isLocal), hasLength(1));

        await repo.removeServer(realId);
        expect(repo.servers, hasLength(1));
        expect(repo.servers.first.isLocal, isTrue);
        expect(repo.activeServerId, AuthRepository.localServerId);
        expect(repo.hasServer, isFalse);
      },
    );

    test(
      "a legacy single-server state migrates and the local library stays entry #1",
      () async {
        const legacyUri = "https://legacy.example.com";
        stubServer(legacyUri);
        await keyValue.store("server_uri", legacyUri);
        await AuthStateToken(username: "user", password: "pass").persist(storage);

        final repo = buildRepository();
        await repo.loadState();

        expect(repo.servers.first.isLocal, isTrue);
        expect(repo.servers.where((s) => s.isLocal), hasLength(1));
        final real = repo.servers.firstWhere((s) => !s.isLocal);
        expect(real.uri, Uri.parse(legacyUri));
        expect(repo.activeServerId, real.id);
        expect(repo.isServerAuthenticated(real.id), isTrue);
      },
    );

    test("the local connection carries no auth and names the local source", () async {
      final repo = buildRepository();
      await repo.loadState();

      final con = repo.connectionFor(AuthRepository.localServerId);
      expect(con.baseUri, AuthRepository.localServerUri);
      expect(con.auth, isA<EmptyAuth>());
      expect(con.serverId, AuthRepository.localServerId);

      final features = repo.featuresFor(AuthRepository.localServerId);
      expect(features.isOpenSubsonic, isTrue);
      expect(features.isCrossonic, isTrue);
      expect(features.loadedExtensions, isTrue);
    });
  });
}
