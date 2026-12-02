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

/// The registry keeps every server's auth state and features under
/// per-server keys, so adding a server must not touch another server's
/// login, and removing one must erase only its own persisted state.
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

        expect(repo.servers, hasLength(1));
        final server = repo.servers.single;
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
        expect(reloaded.servers, hasLength(1));
        expect(
          reloaded.isServerAuthenticated(reloaded.activeServerId!),
          isTrue,
        );
      },
    );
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

        expect(repo.servers, hasLength(2));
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

        expect(repo.servers, hasLength(2));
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
      expect(repo.servers.map((s) => s.id), [firstId]);
      expect(repo.isAuthenticated, isTrue);
      expect(await storage.read("auth_state_$secondId"), isNull);

      final reloaded = buildRepository();
      await reloaded.loadState();
      expect(reloaded.servers.map((s) => s.id), [firstId]);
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
}
