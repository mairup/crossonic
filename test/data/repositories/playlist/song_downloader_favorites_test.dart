/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

/// The offline library is the set [SongDownloader.offlineSongIds] returns: it
/// drives both the enqueue and the deletion of files, so a song joining it is
/// downloaded by the next update and a song leaving it loses its file.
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
  late MockSubsonicRepository repo;
  late KeyValueRepository keyValue;
  late MockFavoritesRepository favorites;

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    keyValue = KeyValueRepository(database: database);
    favorites = MockFavoritesRepository();
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    // the registry API is what the favorites path routes through now: one
    // signed-in server is the N=1 equivalent of the old single-server setup
    when(() => auth.servers).thenReturn([
      ServerConfig(
        id: "s1",
        label: "one",
        uri: Uri.parse("http://music.example:4533"),
      ),
    ]);
    when(() => auth.activeServerId).thenReturn("s1");
    when(() => auth.isServerAuthenticated(any())).thenReturn(true);
    when(() => auth.connectionFor(any())).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    when(
      () => repo.getStarredSongs(),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
  });

  tearDown(() async {
    await database.close();
  });

  SongDownloader makeDownloader({FavoritesRepository? favoritesRepository}) =>
      SongDownloader(
        db: database,
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: keyValue,
        favorites: favoritesRepository ?? favorites,
      );

  Future<void> addSong(String id) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: "",
      title: id,
      displayArtist: "",
      updated: DateTime.now(),
    ),
  );

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  /// Writes a favorite the way the favorites view model does: the repository
  /// stores the row without awaiting it, so the write is given a turn here.
  Future<void> star(FavoritesRepository favoritesRepository, String id) async {
    favoritesRepository.update(FavoriteType.song, id, DateTime.now());
    await settle();
  }

  Future<void> unstar(FavoritesRepository favoritesRepository, String id) async {
    favoritesRepository.update(FavoriteType.song, id, null);
    await settle();
  }

  Future<void> addDownloadedPlaylist(String id, List<String> songIds) async {
    await database.managers.playlistTable.create(
      (o) => o(
        id: id,
        name: id,
        songCount: songIds.length,
        durationMs: 0,
        created: DateTime.now(),
        changed: DateTime.now(),
        download: const Value(true),
      ),
    );
    for (final (index, songId) in songIds.indexed) {
      await database.managers.playlistSongTable.create(
        (o) => o(playlistId: id, songId: songId, index: index),
      );
    }
  }

  group("offlineSongIds", () {
    test("ignores favorite songs while the setting is off", () async {
      final downloader = makeDownloader();
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      await addSong("fav1");
      await star(favoritesRepository, "fav1");

      expect(await downloader.offlineSongIds(), isEmpty);
    });

    test("keeps every favorite song once the setting is on", () async {
      final downloader = makeDownloader();
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      await addSong("fav1");
      await addSong("fav2");
      await star(favoritesRepository, "fav1");
      await star(favoritesRepository, "fav2");

      await downloader.setFavoritesDownload(true);

      expect(await downloader.offlineSongIds(), {"fav1", "fav2"});
    });

    test("drops the favorite songs when the setting is turned off", () async {
      final downloader = makeDownloader();
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      await addSong("fav1");
      await star(favoritesRepository, "fav1");
      await downloader.setFavoritesDownload(true);

      await downloader.setFavoritesDownload(false);

      expect(await downloader.offlineSongIds(), isEmpty);
    });

    test("keeps a favorite that a downloaded playlist still holds", () async {
      final downloader = makeDownloader();
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      await addSong("kept");
      await addSong("dropped");
      await addDownloadedPlaylist("p1", ["kept"]);
      await star(favoritesRepository, "kept");
      await star(favoritesRepository, "dropped");
      await downloader.setFavoritesDownload(true);

      await downloader.setFavoritesDownload(false);

      expect(await downloader.offlineSongIds(), {"kept"});
    });

    test("keeps individually downloaded songs while the setting is off",
        () async {
      final downloader = makeDownloader();
      await database.managers.songDownloadTable.create(
        (o) => o(songId: "single", added: DateTime.now()),
      );

      expect(await downloader.offlineSongIds(), {"single"});
    });

    test("a song unstarred while the setting is on leaves the library",
        () async {
      final downloader = makeDownloader();
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      await addSong("fav1");
      await addSong("fav2");
      await star(favoritesRepository, "fav1");
      await star(favoritesRepository, "fav2");
      await downloader.setFavoritesDownload(true);

      await unstar(favoritesRepository, "fav2");

      expect(await downloader.offlineSongIds(), {"fav1"});
    });

    test("a song starred through the app joins the offline library", () async {
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final downloader = makeDownloader(
        favoritesRepository: favoritesRepository,
      );
      // ids flowing through the app are namespaced: the raw part goes to the
      // server, the namespaced id is what the offline library tracks
      await addSong("s1:starred");
      await downloader.setFavoritesDownload(true);
      when(
        () => subsonic.star(
          any(),
          ids: any(named: "ids"),
          albumIds: any(named: "albumIds"),
          artistIds: any(named: "artistIds"),
        ),
      ).thenAnswer((_) async => const Result.ok(null));

      await favoritesRepository.setFavorite(FavoriteType.song, "s1:starred", true);
      await settle();

      expect(await downloader.offlineSongIds(), {"s1:starred"});
    });

    test("a song starred later is picked up by the next update", () async {
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final downloader = makeDownloader(
        favoritesRepository: favoritesRepository,
      );
      await addSong("later");
      await downloader.setFavoritesDownload(true);

      await star(favoritesRepository, "later");

      expect(await downloader.offlineSongIds(), {"later"});
    });
  });

  group("setFavoritesDownload", () {
    test("persists the setting", () async {
      final downloader = makeDownloader();

      await downloader.setFavoritesDownload(true);

      expect(downloader.downloadFavorites, isTrue);
      expect(
        await keyValue.loadBool(SongDownloader.favoritesDownloadKey),
        isTrue,
      );
    });

    test("forgets the setting when it is turned off", () async {
      final downloader = makeDownloader();

      await downloader.setFavoritesDownload(true);
      await downloader.setFavoritesDownload(false);

      expect(downloader.downloadFavorites, isFalse);
      expect(
        await keyValue.loadBool(SongDownloader.favoritesDownloadKey),
        isFalse,
      );
    });

    test("fetches the current favorites when it is enabled", () async {
      final downloader = makeDownloader();

      await downloader.setFavoritesDownload(true);

      verify(() => repo.getStarredSongs()).called(1);
    });

    test("does nothing when the setting does not change", () async {
      final downloader = makeDownloader();
      await downloader.setFavoritesDownload(true);

      final result = await downloader.setFavoritesDownload(true);

      expect(result, isA<Ok>());
      verify(() => repo.getStarredSongs()).called(1);
    });

    test("stays off and reports the error when favorites cannot be fetched",
        () async {
      final downloader = makeDownloader();
      when(() => repo.getStarredSongs()).thenAnswer(
        (_) async => Result.error(Exception("server unreachable")),
      );

      final result = await downloader.setFavoritesDownload(true);

      expect(result, isA<Err>());
      expect(downloader.downloadFavorites, isFalse);
      expect(
        await keyValue.loadBool(SongDownloader.favoritesDownloadKey),
        isNull,
      );
    });
  });

  test("listens to the favorites repository while it lives", () {
    final downloader = makeDownloader();
    verify(() => favorites.addListener(any())).called(1);

    downloader.dispose();

    verify(() => favorites.removeListener(any())).called(1);
  });
}
