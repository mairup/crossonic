/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart'
    show KeyValueStore;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockDatabase extends Mock implements db.Database {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockKeyValueStore extends Mock implements KeyValueStore {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

void main() {
  setUpAll(() {
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(<String, Iterable<String>>{});
  });

  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockSubsonicRepository repo;
  late MockKeyValueStore keyValue;
  late MockFavoritesRepository favorites;

  Connection connection(String host) => Connection(
    baseUri: Uri.parse("http://$host:4533"),
    auth: MockSubsonicAuth(),
    supportsPost: false,
  );

  setUp(() {
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    keyValue = MockKeyValueStore();
    favorites = MockFavoritesRepository();
    // setSyncQuality writes the policy through the store, so the mock answers
    when(() => keyValue.store<String>(any(), any())).thenAnswer((_) async {});
    when(() => auth.activeServerId).thenReturn("srvA");
    when(() => auth.con).thenReturn(connection("a.example"));
    when(() => auth.connectionFor("srvA")).thenReturn(connection("a.example"));
    when(() => auth.connectionFor("srvB")).thenReturn(connection("b.example"));
    when(
      () => subsonic.generateQuery(
        any(),
        any(),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenAnswer(
      (i) => i.positionalArguments[0] as Map<String, Iterable<String>>,
    );
  });

  SongDownloader makeDownloader() => SongDownloader(
    db: MockDatabase(),
    auth: auth,
    subsonic: subsonic,
    subsonicRepo: repo,
    keyValue: keyValue,
    favorites: favorites,
    localFormat: (id) async => null,
  );

  test(
    'a server-B song download URL uses server B connection and raw id',
    () async {
      // best quality builds the URL without a metadata round-trip
      final downloader = makeDownloader();
      await downloader.setSyncQuality(SyncQuality.best);

      final uri = await downloader.downloadUriFor(scopeId("srvB", "song1"));

      expect(uri!.host, "b.example");
      expect(uri.path, "/rest/download");
      expect(uri.queryParameters["id"], "song1");
      verify(() => auth.connectionFor("srvB")).called(1);
      verifyNever(() => auth.connectionFor("srvA"));
    },
  );

  test(
    'an unscoped song download URL falls back to the active server',
    () async {
      final downloader = makeDownloader();
      await downloader.setSyncQuality(SyncQuality.best);

      final uri = await downloader.downloadUriFor("song1");

      expect(uri!.host, "a.example");
      expect(uri.queryParameters["id"], "song1");
      verify(() => auth.connectionFor("srvA")).called(1);
      verifyNever(() => auth.connectionFor("srvB"));
    },
  );

  test('a local-library song yields no download URL', () async {
    final downloader = makeDownloader();
    await downloader.setSyncQuality(SyncQuality.best);

    final uri = await downloader.downloadUriFor(
      scopeId(AuthRepository.localServerId, "abc"),
    );

    expect(uri, isNull);
    verifyNever(() => auth.connectionFor(any()));
    verifyNever(() => repo.getSong(any()));
  });
}
