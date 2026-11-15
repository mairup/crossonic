/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

/// The offline favorites list is built from the local database: the
/// `favorites` rows of type song joined with their `song_table` metadata.
/// The server is unreachable when this is asked for, so the join and the
/// ordering have to be right without any server data.
void main() {
  late db.Database database;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late FavoritesRepository favorites;
  late SongRepository songRepository;

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    favorites = FavoritesRepository(
      auth: auth,
      subsonic: subsonic,
      database: database,
    );
    songRepository = SongRepository(db: database, favorites: favorites);
  });

  tearDown(() async {
    await database.close();
  });

  Future<void> addSong(String id, {String? title}) =>
      database.managers.songTable.create(
        (o) => o(
          id: id,
          coverId: "",
          title: title ?? "Title $id",
          displayArtist: "Artist",
          updated: DateTime.now(),
          durationMs: const Value(1000),
        ),
      );

  /// Writes a favorite the way the repository does: the row is created
  /// without being awaited, so the write is given a turn here.
  Future<void> star(String id, DateTime starred, {String type = "song"}) async {
    favorites.updateAll([(type: FavoriteType.values.byName(type), id: id, starred: starred)]);
    await Future<void>.delayed(Duration.zero);
  }

  group("localFavoriteSongs", () {
    test("returns the favorite songs with their local metadata", () async {
      await addSong("fav1");
      await star("fav1", DateTime(2026, 11, 1));

      final songs = await songRepository.localFavoriteSongs();

      expect(songs.map((s) => s.id), ["fav1"]);
      expect(songs.single.title, "Title fav1");
      expect(songs.single.duration, const Duration(milliseconds: 1000));
    });

    test("ignores starred albums and artists", () async {
      await addSong("fav1");
      await star("fav1", DateTime(2026, 11, 1));
      await star("album1", DateTime(2026, 11, 2), type: "album");
      await star("artist1", DateTime(2026, 11, 3), type: "artist");

      final songs = await songRepository.localFavoriteSongs();

      expect(songs.map((s) => s.id), ["fav1"]);
    });

    test("skips a favorite whose song metadata is not in the local library",
        () async {
      await addSong("known");
      await star("known", DateTime(2026, 11, 1));
      await star("unknown", DateTime(2026, 11, 2));

      final songs = await songRepository.localFavoriteSongs();

      expect(songs.map((s) => s.id), ["known"]);
    });

    test("lists the most recently starred first", () async {
      await addSong("old");
      await addSong("new");
      await star("old", DateTime(2026, 10, 1));
      await star("new", DateTime(2026, 11, 10));

      final songs = await songRepository.localFavoriteSongs();

      expect(songs.map((s) => s.id), ["new", "old"]);
    });

    test("is empty when nothing is starred", () async {
      await addSong("unstarred");

      expect(await songRepository.localFavoriteSongs(), isEmpty);
    });
  });
}
