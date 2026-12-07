/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_aggregate_writer.dart';
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_subsonic_service.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const fixturePath = 'test/fixtures/local_library';

/// A compact fixture row for the local index.
class SongSpec {
  final String uuid;
  final String path;
  final String? artist;
  final List<String> artists;
  final String? album;
  final String? albumArtist;
  final int? year;
  final String? genre;
  final int? durationMs;
  final bool hasCover;
  final String? coverId;
  final String state;
  final DateTime scannedAt;

  const SongSpec({
    required this.uuid,
    required this.path,
    this.artist,
    this.artists = const [],
    this.album,
    this.albumArtist,
    this.year,
    this.genre,
    this.durationMs,
    this.hasCover = false,
    this.coverId,
    this.state = 'indexed',
    required this.scannedAt,
  });
}

SongSpec spec(
  String uuid, {
  String? artist,
  List<String>? artists,
  String? album,
  String? albumArtist,
  int? year,
  String? genre,
  int? durationMs,
  bool hasCover = false,
  String? coverId,
  String state = 'indexed',
  DateTime? scannedAt,
}) => SongSpec(
  uuid: uuid,
  path: '$uuid.mp3',
  artist: artist,
  artists: artists ?? (artist == null ? const [] : [artist]),
  album: album,
  albumArtist: albumArtist,
  year: year,
  genre: genre,
  durationMs: durationMs,
  hasCover: hasCover,
  coverId: coverId,
  state: state,
  scannedAt: scannedAt ?? DateTime.utc(2024, 1, 1),
);

db.LocalSongsTableCompanion companionOf(SongSpec s) =>
    db.LocalSongsTableCompanion.insert(
      uuid: s.uuid,
      path: s.path,
      title: Value('${s.uuid} title'),
      artist: Value(s.artist),
      artists: Value(s.artists),
      album: Value(s.album),
      albumArtist: Value(s.albumArtist),
      year: Value(s.year),
      genre: Value(s.genre),
      durationMs: Value(s.durationMs),
      hasCover: Value(s.hasCover),
      coverId: Value(s.coverId),
      state: Value(s.state),
      lastModified: s.scannedAt,
      scannedAt: s.scannedAt,
    );

Future<void> insertSongs(db.Database database, Iterable<SongSpec> songs) async {
  await database.batch(
    (batch) => batch.insertAll(
      database.localSongsTable,
      songs.map(companionOf),
    ),
  );
}

Future<void> starAlbum(db.Database database, String albumId) async {
  await database
      .into(database.favoritesTable)
      .insert(
        db.FavoritesTableCompanion.insert(
          id: 'local:$albumId',
          starred: DateTime.utc(2024, 6, 1),
          type: 'album',
        ),
      );
}

/// Normalised, order-independent snapshots of the three aggregate tables.
/// DateTimes collapse to epoch millis so a stored-text round trip can never
/// differ on the `isUtc` flag alone.
typedef Aggregates =
    ({
      List<List<Object?>> albums,
      List<List<Object?>> artists,
      List<List<Object?>> genres,
    });

Future<Aggregates> snapshot(db.Database database) async {
  final albums = await database.select(database.localAlbumAggregateTable).get();
  final artists = await database.select(database.localArtistAggregateTable).get();
  final genres = await database.select(database.localGenreAggregateTable).get();

  List<List<Object?>> normAlbums() {
    final rows =
        albums
            .map(
              (a) => <Object?>[
                a.albumId,
                a.albumArtistId,
                a.name,
                a.normalisedName,
                a.albumArtistName,
                a.year,
                a.songCount,
                a.durationMs,
                a.coverId,
                a.newestAddedAt.millisecondsSinceEpoch,
                a.playCount,
                a.starred,
              ],
            )
            .toList()
          ..sort((x, y) => '$x'.compareTo('$y'));
    return rows;
  }

  List<List<Object?>> normArtists() {
    final rows =
        artists
            .map(
              (a) => <Object?>[
                a.artistId,
                a.name,
                a.indexKey,
                a.albumCount,
                a.songCount,
                a.durationMs,
                a.newestAddedAt.millisecondsSinceEpoch,
              ],
            )
            .toList()
          ..sort((x, y) => '$x'.compareTo('$y'));
    return rows;
  }

  List<List<Object?>> normGenres() {
    final rows =
        genres
            .map((g) => <Object?>[g.genre, g.songCount, g.albumCount])
            .toList()
          ..sort((x, y) => '$x'.compareTo('$y'));
    return rows;
  }

  return (
    albums: normAlbums(),
    artists: normArtists(),
    genres: normGenres(),
  );
}

/// A from-scratch recompute: a fresh database holding exactly [songs] (plus a
/// star on each id in [starredAlbums]), rebuilt once. This is the reference
/// every mutation's rollups are checked against.
Future<Aggregates> recompute(
  Iterable<SongSpec> songs, {
  Set<String> starredAlbums = const {},
}) async {
  final reference = db.Database(NativeDatabase.memory());
  try {
    await insertSongs(reference, songs);
    for (final albumId in starredAlbums) {
      await starAlbum(reference, albumId);
    }
    await LocalAggregateWriter(database: reference).rebuild();
    return await snapshot(reference);
  } finally {
    await reference.close();
  }
}

void expectAggregates(Aggregates actual, Aggregates expected, {String? reason}) {
  expect(actual.albums, expected.albums, reason: reason ?? 'album aggregates');
  expect(actual.artists, expected.artists, reason: reason ?? 'artist aggregates');
  expect(actual.genres, expected.genres, reason: reason ?? 'genre aggregates');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final con = Connection(
    baseUri: AuthRepository.localServerUri,
    auth: EmptyAuth(),
    supportsPost: false,
    serverId: AuthRepository.localServerId,
  );

  // A fixture exercising every grouping rule: two albums, a featured guest
  // (credited but owning no album), an album-less song, and an unreadable row
  // that must stay out of the rollups.
  final alpha = localAlbumId('Alpha Album', 'Main Artist');
  final beta = localAlbumId('Beta Album', 'Second Artist');
  final mainId = localArtistId('Main Artist');
  final guestId = localArtistId('Featured Guest');
  final secondId = localArtistId('Second Artist');

  List<SongSpec> fixture() => [
    spec(
      'u1',
      artist: 'Main Artist',
      artists: const ['Main Artist', 'Featured Guest'],
      album: 'Alpha Album',
      albumArtist: 'Main Artist',
      year: 2020,
      genre: 'Rock',
      durationMs: 100000,
      hasCover: true,
      coverId: 'cover1',
      scannedAt: DateTime.utc(2024, 1, 1),
    ),
    spec(
      'u2',
      artist: 'Main Artist',
      album: 'Alpha Album',
      albumArtist: 'Main Artist',
      year: 2021,
      genre: 'Rock',
      durationMs: 200000,
      scannedAt: DateTime.utc(2024, 1, 2),
    ),
    spec(
      'u3',
      artist: 'Second Artist',
      album: 'Beta Album',
      albumArtist: 'Second Artist',
      year: 2019,
      genre: 'Pop',
      durationMs: 150000,
      scannedAt: DateTime.utc(2024, 1, 3),
    ),
    // no album: out of the album rollup, still credited + genre-counted
    spec(
      'u4',
      artist: 'Main Artist',
      genre: 'Rock',
      durationMs: 50000,
      scannedAt: DateTime.utc(2024, 1, 4),
    ),
    // unreadable: excluded from every rollup
    spec(
      'u5',
      artist: 'Main Artist',
      album: 'Alpha Album',
      albumArtist: 'Main Artist',
      genre: 'Rock',
      state: 'unreadable',
      scannedAt: DateTime.utc(2024, 1, 5),
    ),
  ];

  group('rebuild', () {
    test('computes album, artist and genre rollups from the index', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      await insertSongs(database, fixture());
      await LocalAggregateWriter(database: database).rebuild();

      final snap = await snapshot(database);

      // --- albums -----------------------------------------------------------
      expect(snap.albums, hasLength(2));
      expect(
        snap.albums,
        containsAll([
          <Object?>[
            alpha,
            mainId,
            'Alpha Album',
            'alpha album',
            'Main Artist',
            2020, // smallest positive year
            2, // u1 + u2 (u5 is unreadable)
            300000,
            'cover1', // first row carrying a cover
            DateTime.utc(2024, 1, 2).millisecondsSinceEpoch, // newest scannedAt
            0, // no local play counts
            false,
          ],
          <Object?>[
            beta,
            secondId,
            'Beta Album',
            'beta album',
            'Second Artist',
            2019,
            1,
            150000,
            isNull, // no cover indexed
            DateTime.utc(2024, 1, 3).millisecondsSinceEpoch,
            0,
            false,
          ],
        ]),
      );

      // --- artists ----------------------------------------------------------
      // Main Artist owns Alpha (albumCount 1) and is credited on u1/u2/u4.
      // Featured Guest is credited (artists list) but owns nothing.
      expect(snap.artists, hasLength(3));
      expect(
        snap.artists,
        containsAll([
          <Object?>[
            mainId,
            'Main Artist',
            'M',
            1, // owned albums
            3, // credited songs u1/u2/u4
            350000,
            DateTime.utc(2024, 1, 4).millisecondsSinceEpoch,
          ],
          <Object?>[
            guestId,
            'Featured Guest',
            'F',
            0, // owns no album
            1, // credited on u1
            100000,
            DateTime.utc(2024, 1, 1).millisecondsSinceEpoch,
          ],
          <Object?>[
            secondId,
            'Second Artist',
            'S',
            1,
            1,
            150000,
            DateTime.utc(2024, 1, 3).millisecondsSinceEpoch,
          ],
        ]),
      );

      // --- genres -----------------------------------------------------------
      // Rock: u1/u2/u4 (u5 unreadable) across one album (Alpha); u4 has no
      // album so it adds no album key. Pop: u3 across Beta.
      expect(snap.genres, hasLength(2));
      expect(
        snap.genres,
        containsAll([
          <Object?>['Rock', 3, 1],
          <Object?>['Pop', 1, 1],
        ]),
      );
    });

    test('matches a from-scratch recompute on the same fixture', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      await insertSongs(database, fixture());
      await LocalAggregateWriter(database: database).rebuild();

      expectAggregates(await snapshot(database), await recompute(fixture()));
    });

    test('an empty index produces empty rollups', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      await LocalAggregateWriter(database: database).rebuild();

      final snap = await snapshot(database);
      expect(snap.albums, isEmpty);
      expect(snap.artists, isEmpty);
      expect(snap.genres, isEmpty);
    });
  });

  group('star / unstar', () {
    // `star`/`unstar` only touch the favorites table and the album rollup's
    // starred flag; they never read the library, so an unscanned source is a
    // valid seam here.
    LocalSubsonicService serviceOn(db.Database database) =>
        LocalSubsonicService(
          database: database,
          library: LocalLibrarySource(database: database),
        );

    test('a service album star flips the rollup and stays recompute-equal', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      await insertSongs(database, fixture());
      final writer = LocalAggregateWriter(database: database);
      await writer.rebuild();
      final service = serviceOn(database);

      await service.star(con, albumIds: [alpha]);
      final starred = await (database.select(
        database.localAlbumAggregateTable,
      )..where((t) => t.albumId.equals(alpha))).getSingle();
      expect(starred.starred, isTrue);
      // the targeted flip equals a full recompute that reads the favorite
      expectAggregates(
        await snapshot(database),
        await recompute(fixture(), starredAlbums: {alpha}),
      );

      await service.unstar(con, albumIds: [alpha]);
      final unstarred = await (database.select(
        database.localAlbumAggregateTable,
      )..where((t) => t.albumId.equals(alpha))).getSingle();
      expect(unstarred.starred, isFalse);
      expectAggregates(await snapshot(database), await recompute(fixture()));
    });

    test('a song or artist star touches no aggregate row', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      await insertSongs(database, fixture());
      final writer = LocalAggregateWriter(database: database);
      await writer.rebuild();
      final before = await snapshot(database);
      expect(before.albums, isNotEmpty);
      final service = serviceOn(database);

      // song + artist stars carry no aggregate column, so the rollups are
      // byte-identical before and after
      await service.star(con, ids: ['u1'], artistIds: [mainId]);
      expectAggregates(await snapshot(database), before);
      await service.unstar(con, ids: ['u1'], artistIds: [mainId]);
      expectAggregates(await snapshot(database), before);
    });
  });

  group('metadata edit and delete', () {
    test('editing a row then rebuilding equals a fresh recompute', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      final songs = fixture();
      await insertSongs(database, songs);
      final writer = LocalAggregateWriter(database: database);
      await writer.rebuild();

      // a metadata edit moves u3 from Pop to Jazz and re-dates it
      await (database.update(
        database.localSongsTable,
      )..where((t) => t.uuid.equals('u3'))).write(
        db.LocalSongsTableCompanion(
          genre: const Value('Jazz'),
          scannedAt: Value(DateTime.utc(2024, 2, 2)),
        ),
      );
      await writer.rebuild();

      final edited = songs
          .map(
            (s) => s.uuid == 'u3'
                ? SongSpec(
                    uuid: s.uuid,
                    path: s.path,
                    artist: s.artist,
                    artists: s.artists,
                    album: s.album,
                    albumArtist: s.albumArtist,
                    year: s.year,
                    genre: 'Jazz',
                    durationMs: s.durationMs,
                    hasCover: s.hasCover,
                    coverId: s.coverId,
                    state: s.state,
                    scannedAt: DateTime.utc(2024, 2, 2),
                  )
                : s,
          )
          .toList();
      expectAggregates(await snapshot(database), await recompute(edited));
    });

    test('deleting a row then rebuilding equals a fresh recompute', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      final songs = fixture();
      await insertSongs(database, songs);
      final writer = LocalAggregateWriter(database: database);
      await writer.rebuild();

      await (database.delete(
        database.localSongsTable,
      )..where((t) => t.uuid.equals('u3'))).go();
      await writer.rebuild();

      final remaining = songs.where((s) => s.uuid != 'u3').toList();
      expectAggregates(await snapshot(database), await recompute(remaining));
    });

    test('clear empties every rollup', () async {
      final database = db.Database(NativeDatabase.memory());
      addTearDown(database.close);
      await insertSongs(database, fixture());
      final writer = LocalAggregateWriter(database: database);
      await writer.rebuild();
      expect((await snapshot(database)).albums, isNotEmpty);

      await writer.clear();
      final snap = await snapshot(database);
      expect(snap.albums, isEmpty);
      expect(snap.artists, isEmpty);
      expect(snap.genres, isEmpty);
    });
  });

  group('scan hooks', () {
    late Directory temp;
    late Directory music;
    late db.Database database;
    late LocalLibrarySource library;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('agg_scan');
      music = Directory(p.join(temp.path, 'music'));
      copyDirectory(Directory(fixturePath), music);
      database = db.Database(NativeDatabase.memory());
      library = LocalLibrarySource(database: database, folder: music.path);
    });

    tearDown(() async {
      await database.close();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('a full scan builds rollups equal to a recompute', () async {
      final report = await library.scan();
      expect(report.indexed, greaterThan(0));

      final songs = await (database.select(
        database.localSongsTable,
      )..where((t) => t.state.equals('indexed'))).get();
      expectAggregates(await snapshot(database), await recomputeFromData(songs));
    });

    test('an incremental scan (a new file) rebuilds the rollups', () async {
      await library.scan();
      // drop a copy of a fixture track into the album directory: a new row on
      // the next pass, so the rollups must grow with it
      final source = File(p.join(fixturePath, openingRelPath));
      final target = File(
        p.join(music.path, 'Test Artist', 'First Album (2019)', '01 - Copy.mp3'),
      );
      target.parent.createSync(recursive: true);
      source.copySync(target.path);

      final report = await library.scan();
      expect(report.indexed, 1);
      expect(report.updated, 0);

      final songs = await (database.select(
        database.localSongsTable,
      )..where((t) => t.state.equals('indexed'))).get();
      expectAggregates(await snapshot(database), await recomputeFromData(songs));
    });

    test('a no-op scan performs zero aggregate writes', () async {
      await library.scan();
      // poison one rollup row: if the no-op scan rebuilt, this would be healed
      final albumRows = await database.select(
        database.localAlbumAggregateTable,
      ).get();
      expect(albumRows, isNotEmpty);
      final victim = albumRows.first.albumId;
      await (database.update(
        database.localAlbumAggregateTable,
      )..where((t) => t.albumId.equals(victim))).write(
        const db.LocalAlbumAggregateTableCompanion(songCount: Value(-1)),
      );
      final poisoned = await snapshot(database);

      final report = await library.scan();
      expect(report.indexed, 0);
      expect(report.updated, 0);
      expect(report.removed, 0);

      // the poison survives => rebuild never ran => zero aggregate writes
      expectAggregates(await snapshot(database), poisoned);
    });

    test('a scan that removed a file deletes the row and rebuilds', () async {
      await library.scan();
      final removed = File(p.join(music.path, openingRelPath));
      expect(removed.existsSync(), isTrue);
      removed.deleteSync();

      final report = await library.scan();
      expect(report.removed, 1);

      final songs = await (database.select(
        database.localSongsTable,
      )..where((t) => t.state.equals('indexed'))).get();
      expectAggregates(await snapshot(database), await recomputeFromData(songs));
    });

    test('clearing the folder removes the rollups with the songs', () async {
      await library.scan();
      expect((await snapshot(database)).albums, isNotEmpty);

      await library.clear();
      final snap = await snapshot(database);
      expect(snap.albums, isEmpty);
      expect(snap.artists, isEmpty);
      expect(snap.genres, isEmpty);
    });
  });
}

const openingRelPath = 'Test Artist/First Album (2019)/01 - Opening Track.mp3';

void copyDirectory(Directory source, Directory destination) {
  destination.createSync(recursive: true);
  for (final entity in source.listSync(recursive: true, followLinks: false)) {
    final relative = p.relative(entity.path, from: source.path);
    final target = p.join(destination.path, relative);
    if (entity is Directory) {
      Directory(target).createSync(recursive: true);
    } else if (entity is File) {
      File(target).parent.createSync(recursive: true);
      entity.copySync(target);
    }
  }
}

/// Rebuilds a fresh database from already-read [db.LocalSongsTableData] rows
/// (the scan tests read their fixtures out of the index first).
Future<Aggregates> recomputeFromData(
  List<db.LocalSongsTableData> songs, {
  Set<String> starredAlbums = const {},
}) async {
  final reference = db.Database(NativeDatabase.memory());
  try {
    await reference.batch(
      (batch) => batch.insertAll(reference.localSongsTable, songs),
    );
    for (final albumId in starredAlbums) {
      await starAlbum(reference, albumId);
    }
    await LocalAggregateWriter(database: reference).rebuild();
    return await snapshot(reference);
  } finally {
    await reference.close();
  }
}