/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/starred2_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

/// The favorites table is what the offline library reads, so both the row a
/// favorite writes and the row a full sync prunes are part of the contract.
void main() {
  setUpAll(() {
    registerFallbackValue(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    registerFallbackValue(<String>[]);
  });

  late db.Database database;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late FavoritesRepository favorites;

  Connection connection(String host) => Connection(
    baseUri: Uri.parse("http://$host:4533"),
    auth: MockSubsonicAuth(),
    supportsPost: false,
  );

  ServerConfig server(String id, String host) =>
      ServerConfig(id: id, label: host, uri: Uri.parse("http://$host:4533"));

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    when(() => auth.isAuthenticated).thenReturn(true);
    when(() => auth.activeServerId).thenReturn("srv");
    when(() => auth.servers).thenReturn([server("srv", "music.example")]);
    when(() => auth.isServerAuthenticated(any())).thenReturn(true);
    when(() => auth.connectionFor("srv"))
        .thenReturn(connection("music.example"));
    when(() => auth.con).thenReturn(connection("music.example"));
    favorites = FavoritesRepository(
      auth: auth,
      subsonic: subsonic,
      database: database,
    );
  });

  tearDown(() async {
    await database.close();
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test("starring a song writes the database row", () async {
    when(
      () => subsonic.star(
        any(),
        ids: any(named: "ids"),
        albumIds: any(named: "albumIds"),
        artistIds: any(named: "artistIds"),
      ),
    ).thenAnswer((_) async => const Result.ok(null));

    final result = await favorites.setFavorite(
      FavoriteType.song,
      "song1",
      true,
    );
    await settle();

    expect(result, isA<Ok>());
    final rows = await database.managers.favoritesTable.get();
    expect(rows.map((r) => r.id), ["song1"]);
    expect(rows.single.type, FavoriteType.song.name);
  });

  test("unstarring a song deletes the database row", () async {
    favorites.update(FavoriteType.song, "song1", DateTime.now());
    await settle();
    when(
      () => subsonic.unstar(
        any(),
        ids: any(named: "ids"),
        albumIds: any(named: "albumIds"),
        artistIds: any(named: "artistIds"),
      ),
    ).thenAnswer((_) async => const Result.ok(null));

    await favorites.setFavorite(FavoriteType.song, "song1", false);
    await settle();

    expect(await database.managers.favoritesTable.get(), isEmpty);
  });

  test("a full sync drops favorites the server no longer reports", () async {
    await database.managers.favoritesTable.create(
      (o) => o(
        id: "srv:gone",
        type: FavoriteType.song.name,
        starred: DateTime.now(),
      ),
    );
    final load =
        verify(() => auth.addListener(captureAny())).captured.single
            as void Function();
    when(() => subsonic.getStarred2(any()))
        .thenAnswer((_) async => Result.ok(_starred()));

    load();
    await settle();
    await settle();

    expect(await database.managers.favoritesTable.get(), isEmpty);
    expect(favorites.isFavorite(FavoriteType.song, "srv:gone"), isFalse);
  });

  group("multiple servers", () {
    late db.Database db2;
    late MockAuthRepository multiAuth;
    late MockSubsonicService multiSubsonic;
    late FavoritesRepository multi;

    setUp(() {
      db2 = db.Database(NativeDatabase.memory());
      multiAuth = MockAuthRepository();
      multiSubsonic = MockSubsonicService();
      when(() => multiAuth.isAuthenticated).thenReturn(true);
      when(() => multiAuth.activeServerId).thenReturn("srvA");
      when(
        () => multiAuth.servers,
      ).thenReturn([server("srvA", "a.example"), server("srvB", "b.example")]);
      when(() => multiAuth.isServerAuthenticated(any())).thenReturn(true);
      when(() => multiAuth.connectionFor("srvA"))
          .thenReturn(connection("a.example"));
      when(() => multiAuth.connectionFor("srvB"))
          .thenReturn(connection("b.example"));
      multi = FavoritesRepository(
        auth: multiAuth,
        subsonic: multiSubsonic,
        database: db2,
      );
    });

    tearDown(() async {
      await db2.close();
    });

    test("the same raw song id stays distinct per server", () {
      final a = scopeId("srvA", "1");
      final b = scopeId("srvB", "1");
      expect(a, isNot(b));
      expect(scopeRawId(a), "1");
      expect(scopeRawId(b), "1");
    });

    test(
      "star routes each namespaced id to its own server with the raw id",
      () async {
        final calls = <({Connection con, List<String> ids})>[];
        when(
          () => multiSubsonic.star(
            any(),
            ids: any(named: "ids"),
            albumIds: any(named: "albumIds"),
            artistIds: any(named: "artistIds"),
          ),
        ).thenAnswer((invocation) async {
          calls.add((
            con: invocation.positionalArguments[0] as Connection,
            ids: (invocation.namedArguments[#ids] as List<String>?) ?? [],
          ));
          return const Result.ok(null);
        });

        await multi.setFavorite(FavoriteType.song, scopeId("srvA", "1"), true);
        await multi.setFavorite(FavoriteType.song, scopeId("srvB", "1"), true);

        expect(calls, hasLength(2));
        expect(calls[0].con.baseUri.host, "a.example");
        expect(calls[0].ids, ["1"]);
        expect(calls[1].con.baseUri.host, "b.example");
        expect(calls[1].ids, ["1"]);
      },
    );

    test(
      "unstar routes each namespaced id to its own server with the raw id",
      () async {
        final calls = <({Connection con, List<String> ids})>[];
        when(
          () => multiSubsonic.unstar(
            any(),
            ids: any(named: "ids"),
            albumIds: any(named: "albumIds"),
            artistIds: any(named: "artistIds"),
          ),
        ).thenAnswer((invocation) async {
          calls.add((
            con: invocation.positionalArguments[0] as Connection,
            ids: (invocation.namedArguments[#ids] as List<String>?) ?? [],
          ));
          return const Result.ok(null);
        });

        multi.update(FavoriteType.song, scopeId("srvA", "1"), DateTime.now());
        multi.update(FavoriteType.song, scopeId("srvB", "1"), DateTime.now());
        await settle();

        await multi.setFavorite(FavoriteType.song, scopeId("srvB", "1"), false);

        expect(calls, hasLength(1));
        expect(calls.single.con.baseUri.host, "b.example");
        expect(calls.single.ids, ["1"]);
      },
    );
  });
}

Starred2Model _starred() => Starred2Model(song: [], album: [], artist: []);
