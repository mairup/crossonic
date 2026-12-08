/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_subsonic_service.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden_serialization.dart';

/// Bounded-query proof for the local read paths.
///
/// Builds a deterministic 5,000-row fixture, wraps the database executor in a
/// counting [QueryInterceptor] and measures one call of each read path:
///   * `getArtists` must be served entirely from the aggregate rollups — no
///     statement may touch the raw `local_songs` table, and the total row
///     count must stay far below the fixture size;
///   * `getAlbumList2` (newest, paged) and `getSongsByGenre` must page in SQL
///     instead of loading the index.
///
/// Every measured model is compared against the model a plain (uninstrumented)
/// database returns for the identical fixture, so the instrumentation cannot
/// silently change behaviour. The canonical-JSON sha256 of each model is
/// printed so the same fixture can be compared across implementations.
///
/// The boundedness assertions describe the aggregate-serving implementation.
/// Run with `EXPECT_BOUNDED=0` to record the query counts of an
/// implementation that still full-loads the index (measurement mode): the
/// model-equality assertions still run, the boundedness ones are skipped, and
/// the measured counts are printed either way.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final expectBounded = Platform.environment['EXPECT_BOUNDED'] != '0';

  const rowCount = 5000;
  const albumCount = 500;
  const tracksPerAlbum = rowCount ~/ albumCount; // 10
  const artistCount = 50;
  const genreNames = <String>[
    'Rock',
    'Jazz',
    'Electronic',
    'Classical',
    'Folk',
    'Hip-Hop',
    'Ambient',
    'Prog Rock',
  ];

  final con = Connection(
    baseUri: Uri.parse('local://local'),
    auth: EmptyAuth(),
    supportsPost: false,
    serverId: 'local',
  );

  String artistName(int i) => 'Bounded Artist ${i.toString().padLeft(3, '0')}';
  String albumName(int i) => 'Bounded Album ${i.toString().padLeft(4, '0')}';

  db.LocalSongsTableCompanion songRow({
    required int album,
    required int track,
    String state = 'indexed',
  }) {
    final artist = album % artistCount;
    final name = artistName(artist);
    final scannedAt = DateTime.utc(2026, 1, 1).add(Duration(days: album % 300));
    return db.LocalSongsTableCompanion.insert(
      uuid: 'bounded-a${album.toString().padLeft(4, '0')}-t$track',
      path: 'Bounded Music/$name/${albumName(album)}/$track.flac',
      title: Value('Bounded Song ${album * tracksPerAlbum + track}'),
      artist: Value(name),
      artists: Value([name]),
      album: Value(albumName(album)),
      albumArtist: Value(name),
      year: Value(1990 + (album % 30)),
      genre: Value(genreNames[album % genreNames.length]),
      discNumber: const Value(1),
      trackNumber: Value(track),
      durationMs: Value(180000 + (album * 7 + track * 13) % 120000),
      codec: const Value('flac'),
      bitrate: const Value(320),
      sampleRate: const Value(44100),
      hasCover: Value(album % 5 != 0),
      coverId: Value(album % 5 != 0 ? 'bounded-cover-$album' : null),
      state: Value(state),
      lastModified: scannedAt,
      fileSize: const Value(40000000),
      scannedAt: scannedAt,
    );
  }

  /// Inserts [rowCount] indexed rows plus a handful of non-indexed decoys and
  /// starred favorites. Deterministic: no clock, no random, no file system.
  Future<db.Database> buildBoundedFixture(QueryExecutor? executor) async {
    final database = db.Database(executor ?? NativeDatabase.memory());
    final rows = <db.LocalSongsTableCompanion>[
      for (var album = 0; album < albumCount; album++)
        for (var track = 1; track <= tracksPerAlbum; track++)
          songRow(album: album, track: track),
      // Decoys that must never be served; extra rows on top of the 5,000
      // indexed ones.
      songRow(album: 0, track: 99, state: 'pending'),
      songRow(album: 1, track: 99, state: 'failed'),
    ];
    await database.transaction(() async {
      await database.batch(
        (batch) => batch.insertAll(database.localSongsTable, rows),
      );
      // Starred favorites: every 50th album, every 10th artist, one song, and
      // a non-local decoy that must never surface. The ids use the real
      // derivations (localAlbumId / localArtistId) so the star state actually
      // lands on the albums and artists the read paths report.
      await database.batch(
        (batch) => batch.insertAll(
          database.favoritesTable,
          [
            for (var album = 0; album < albumCount; album += 50)
              db.FavoritesTableCompanion.insert(
                id:
                    'local:${localAlbumId(albumName(album), artistName(album % artistCount))}',
                starred: DateTime.utc(2026, 2, 1),
                type: 'album',
              ),
            for (var artist = 0; artist < artistCount; artist += 10)
              db.FavoritesTableCompanion.insert(
                id: 'local:${localArtistId(artistName(artist))}',
                starred: DateTime.utc(2026, 2, 2),
                type: 'artist',
              ),
            db.FavoritesTableCompanion.insert(
              id: 'local:bounded-a0000-t1',
              starred: DateTime.utc(2026, 2, 3),
              type: 'song',
            ),
            db.FavoritesTableCompanion.insert(
              id: 'navidrome:r-deadbeef',
              starred: DateTime.utc(2026, 2, 4),
              type: 'artist',
            ),
          ],
        ),
      );
    });
    return database;
  }

  LocalSubsonicService serviceFor(db.Database database) =>
      LocalSubsonicService(
        database: database,
        library: LocalLibrarySource(database: database),
      );

  String canonicalOf(Result<Object?> result) =>
      canonicalGoldenJson(resultToJson(result));

  String sha256Of(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  late _CountingInterceptor counter;

  setUp(() {
    counter = _CountingInterceptor();
  });

  test('getArtists is bounded, serves no raw rows and matches the plain model',
      () async {
    // Instrumented database: fixture build + warm-up happen before the
    // measured call, so the measurement window covers exactly one getArtists.
    final instrumented = await buildBoundedFixture(
      NativeDatabase.memory().interceptWith(counter),
    );
    final instrumentedService = serviceFor(instrumented);
    // Warm-up: lets a lazy aggregate bootstrap (or any first-call work) happen
    // outside the measured window. The measured call is steady state.
    await instrumentedService.getArtists(con);
    counter.reset();

    final measured = await instrumentedService.getArtists(con);
    final instrumentedJson = canonicalOf(measured);

    // Plain database, identical fixture: the model the uninstrumented
    // implementation returns for the same library.
    final plain = await buildBoundedFixture(null);
    final plainJson = canonicalOf(await serviceFor(plain).getArtists(con));
    await plain.close();

    // ignore: avoid_print
    print(
      'BOUNDED getArtists: selects=${counter.selects.length} '
      'rows=${counter.totalRows} localSongsSelects=${counter.localSongsSelects.length} '
      'writes=${counter.writes.length} batches=${counter.batches} '
      'sha256=${sha256Of(instrumentedJson)}',
    );

    expect(instrumentedJson, plainJson,
        reason: 'the instrumented getArtists model must equal the plain one');
    expect(counter.writes, isEmpty,
        reason: 'a read path must not write');
    if (expectBounded) {
      expect(counter.localSongsSelects, isEmpty,
          reason: 'getArtists must not read the raw local_songs table at all');
      expect(counter.selects.length, lessThanOrEqualTo(4),
          reason: 'getArtists must issue a bounded number of queries');
      // The rollup reads together return at most one row per artist and one
      // per album — nowhere near the 5,000 indexed songs.
      expect(counter.totalRows, lessThan(rowCount ~/ 4),
          reason: 'getArtists must not full-load the index');
    }

    await instrumented.close();
  });

  test('getAlbumList2 newest pages in SQL and matches the plain model',
      () async {
    final instrumented = await buildBoundedFixture(
      NativeDatabase.memory().interceptWith(counter),
    );
    final instrumentedService = serviceFor(instrumented);
    await instrumentedService.getAlbumList2(
      con,
      AlbumListType.newest,
      size: 10,
    );
    counter.reset();

    final measured = await instrumentedService.getAlbumList2(
      con,
      AlbumListType.newest,
      size: 10,
      offset: 20,
    );
    final instrumentedJson = canonicalOf(measured);

    final plain = await buildBoundedFixture(null);
    final plainJson = canonicalOf(
      await serviceFor(plain)
          .getAlbumList2(con, AlbumListType.newest, size: 10, offset: 20),
    );
    await plain.close();

    // ignore: avoid_print
    print(
      'BOUNDED getAlbumList2: selects=${counter.selects.length} '
      'rows=${counter.totalRows} localSongsSelects=${counter.localSongsSelects.length} '
      'writes=${counter.writes.length} batches=${counter.batches} '
      'sha256=${sha256Of(instrumentedJson)}',
    );

    expect(instrumentedJson, plainJson,
        reason: 'the instrumented getAlbumList2 model must equal the plain one');
    expect(counter.writes, isEmpty, reason: 'a read path must not write');
    if (expectBounded) {
      expect(counter.selects.length, lessThanOrEqualTo(4),
          reason: 'getAlbumList2 must issue a bounded number of queries');
      expect(counter.totalRows, lessThanOrEqualTo(20),
          reason: 'a size-10 page must not read more than a page of rows '
              '(plus rollup lookups)');
    }

    await instrumented.close();
  });

  test('getSongsByGenre filters in SQL and matches the plain model', () async {
    final instrumented = await buildBoundedFixture(
      NativeDatabase.memory().interceptWith(counter),
    );
    final instrumentedService = serviceFor(instrumented);
    await instrumentedService.getSongsByGenre(con, 'Rock', count: 10);
    counter.reset();

    final measured =
        await instrumentedService.getSongsByGenre(con, 'Rock', count: 10);
    final instrumentedJson = canonicalOf(measured);

    final plain = await buildBoundedFixture(null);
    final plainJson =
        canonicalOf(await serviceFor(plain).getSongsByGenre(con, 'Rock', count: 10));
    await plain.close();

    // ignore: avoid_print
    print(
      'BOUNDED getSongsByGenre: selects=${counter.selects.length} '
      'rows=${counter.totalRows} localSongsSelects=${counter.localSongsSelects.length} '
      'writes=${counter.writes.length} batches=${counter.batches} '
      'sha256=${sha256Of(instrumentedJson)}',
    );

    expect(instrumentedJson, plainJson,
        reason:
            'the instrumented getSongsByGenre model must equal the plain one');
    expect(counter.writes, isEmpty, reason: 'a read path must not write');
    if (expectBounded) {
      expect(counter.selects.length, lessThanOrEqualTo(5),
          reason: 'getSongsByGenre must issue a bounded number of queries');
      // The genre rollup plus one paged local_songs read: at most a page of
      // song rows, never the whole index.
      expect(counter.totalRows, lessThanOrEqualTo(200),
          reason: 'getSongsByGenre must page in SQL, not full-load the index');
    }

    await instrumented.close();
  });

  // -- getSongs (card t_55de49ed) -------------------------------------------
  //
  // The old getSongs full-loaded every indexed row (`_indexedRows`) and
  // filtered, sorted and paged in Dart. The rewrite pushes the filters and
  // every SQL-servable sort into one parameterised query; the seeded random
  // draw stays Dart-side by nature (its order is a hash of the caller seed),
  // but even that reads only the matching ids, never the rows. Each case
  // below measures one call against the 5,000-row fixture and compares the
  // model with the plain (uninstrumented) database's.

  test('getSongs seeded random draws in Dart over ids and matches the plain model',
      () async {
    final instrumented = await buildBoundedFixture(
      NativeDatabase.memory().interceptWith(counter),
    );
    final instrumentedService = serviceFor(instrumented);
    // Warm-up: the aggregate bootstrap (and its rebuild writes) happens here.
    await instrumentedService.getSongs(
      con,
      orderBy: SongsSortMode.random,
      seed: 'bounded-seed',
      count: 10,
    );
    counter.reset();

    final measured = await instrumentedService.getSongs(
      con,
      orderBy: SongsSortMode.random,
      seed: 'bounded-seed',
      count: 10,
    );
    final instrumentedJson = canonicalOf(measured);

    final plain = await buildBoundedFixture(null);
    final plainJson = canonicalOf(
      await serviceFor(plain)
          .getSongs(con, orderBy: SongsSortMode.random, seed: 'bounded-seed', count: 10),
    );
    await plain.close();

    final fullRow = counter.fullRowLocalSongsSelects;
    // ignore: avoid_print
    print(
      'BOUNDED getSongs_random: selects=${counter.selects.length} '
      'rows=${counter.totalRows} localSongsSelects=${counter.localSongsSelects.length} '
      'fullRowLocalSongsSelects=${fullRow.length} '
      'fullRowRows=${fullRow.fold<int>(0, (sum, entry) => sum + entry.rows)} '
      'writes=${counter.writes.length} batches=${counter.batches} '
      'sha256=${sha256Of(instrumentedJson)}',
    );

    expect(instrumentedJson, plainJson,
        reason:
            'the instrumented getSongs random model must equal the plain one');
    expect(counter.writes, isEmpty, reason: 'a read path must not write');
    if (expectBounded) {
      // favorites + the id-level draw query + the page's rows: three selects.
      expect(counter.selects.length, lessThanOrEqualTo(4),
          reason: 'getSongs random must issue a bounded number of queries');
      // The draw reads ids only; the rows it serves are the page — never the
      // full index's rows.
      expect(fullRow.length, lessThanOrEqualTo(1),
          reason: 'getSongs random must read full rows for the page only');
      expect(
        fullRow.fold<int>(0, (sum, entry) => sum + entry.rows),
        lessThanOrEqualTo(10),
        reason: 'getSongs random must serve at most one page of rows',
      );
    }

    await instrumented.close();
  });

  test('getSongs starred sort pages in SQL and matches the plain model',
      () async {
    final instrumented = await buildBoundedFixture(
      NativeDatabase.memory().interceptWith(counter),
    );
    final instrumentedService = serviceFor(instrumented);
    await instrumentedService.getSongs(
      con,
      orderBy: SongsSortMode.starred,
      count: 10,
    );
    counter.reset();

    final measured = await instrumentedService.getSongs(
      con,
      orderBy: SongsSortMode.starred,
      count: 10,
      offset: 5,
    );
    final instrumentedJson = canonicalOf(measured);

    final plain = await buildBoundedFixture(null);
    final plainJson = canonicalOf(
      await serviceFor(plain)
          .getSongs(con, orderBy: SongsSortMode.starred, count: 10, offset: 5),
    );
    await plain.close();

    final fullRow = counter.fullRowLocalSongsSelects;
    // ignore: avoid_print
    print(
      'BOUNDED getSongs_starred: selects=${counter.selects.length} '
      'rows=${counter.totalRows} localSongsSelects=${counter.localSongsSelects.length} '
      'fullRowLocalSongsSelects=${fullRow.length} '
      'fullRowRows=${fullRow.fold<int>(0, (sum, entry) => sum + entry.rows)} '
      'writes=${counter.writes.length} batches=${counter.batches} '
      'sha256=${sha256Of(instrumentedJson)}',
    );

    expect(instrumentedJson, plainJson,
        reason:
            'the instrumented getSongs starred model must equal the plain one');
    expect(counter.writes, isEmpty, reason: 'a read path must not write');
    if (expectBounded) {
      // favorites + the joined, ordered, paged id query + the page's rows.
      expect(counter.selects.length, lessThanOrEqualTo(4),
          reason: 'getSongs starred must issue a bounded number of queries');
      expect(fullRow.length, lessThanOrEqualTo(1),
          reason: 'getSongs starred must read full rows for the page only');
      expect(counter.totalRows, lessThanOrEqualTo(30),
          reason: 'a size-10 page must not read more than a page of rows '
              '(plus the favorites lookup)');
    }

    await instrumented.close();
  });

  test('getSongs album filter resolves through the rollup and pages in SQL',
      () async {
    final instrumented = await buildBoundedFixture(
      NativeDatabase.memory().interceptWith(counter),
    );
    final instrumentedService = serviceFor(instrumented);
    final albumId = localAlbumId(
      albumName(42),
      artistName(42 % artistCount),
    );
    await instrumentedService.getSongs(con, albumIds: [albumId], count: 10);
    counter.reset();

    final measured = await instrumentedService.getSongs(
      con,
      albumIds: [albumId],
      count: 10,
    );
    final instrumentedJson = canonicalOf(measured);

    final plain = await buildBoundedFixture(null);
    final plainJson = canonicalOf(
      await serviceFor(plain).getSongs(con, albumIds: [albumId], count: 10),
    );
    await plain.close();

    final fullRow = counter.fullRowLocalSongsSelects;
    // ignore: avoid_print
    print(
      'BOUNDED getSongs_album: selects=${counter.selects.length} '
      'rows=${counter.totalRows} localSongsSelects=${counter.localSongsSelects.length} '
      'fullRowLocalSongsSelects=${fullRow.length} '
      'fullRowRows=${fullRow.fold<int>(0, (sum, entry) => sum + entry.rows)} '
      'writes=${counter.writes.length} batches=${counter.batches} '
      'sha256=${sha256Of(instrumentedJson)}',
    );

    expect(instrumentedJson, plainJson,
        reason:
            'the instrumented getSongs album model must equal the plain one');
    expect(counter.writes, isEmpty, reason: 'a read path must not write');
    if (expectBounded) {
      // favorites + the album rollup lookup + the paged id query + the rows.
      expect(counter.selects.length, lessThanOrEqualTo(5),
          reason: 'getSongs album must issue a bounded number of queries');
      expect(fullRow.length, lessThanOrEqualTo(1),
          reason: 'getSongs album must read full rows for the page only');
      // One album of the fixture carries tracksPerAlbum (10) songs.
      expect(
        fullRow.fold<int>(0, (sum, entry) => sum + entry.rows),
        lessThanOrEqualTo(tracksPerAlbum),
        reason: 'the album filter must serve only that album\'s songs',
      );
    }

    await instrumented.close();
  });

  test('getSongs genre filter and paging stay bounded and match the plain model',
      () async {
    final instrumented = await buildBoundedFixture(
      NativeDatabase.memory().interceptWith(counter),
    );
    final instrumentedService = serviceFor(instrumented);
    await instrumentedService.getSongs(con, genres: ['Rock'], count: 5);
    counter.reset();

    final measured = await instrumentedService.getSongs(
      con,
      genres: const ['Rock'],
      count: 5,
      offset: 5,
    );
    final instrumentedJson = canonicalOf(measured);

    final plain = await buildBoundedFixture(null);
    final plainJson = canonicalOf(
      await serviceFor(plain)
          .getSongs(con, genres: const ['Rock'], count: 5, offset: 5),
    );
    await plain.close();

    final fullRow = counter.fullRowLocalSongsSelects;
    // ignore: avoid_print
    print(
      'BOUNDED getSongs_genre: selects=${counter.selects.length} '
      'rows=${counter.totalRows} localSongsSelects=${counter.localSongsSelects.length} '
      'fullRowLocalSongsSelects=${fullRow.length} '
      'fullRowRows=${fullRow.fold<int>(0, (sum, entry) => sum + entry.rows)} '
      'writes=${counter.writes.length} batches=${counter.batches} '
      'sha256=${sha256Of(instrumentedJson)}',
    );

    expect(instrumentedJson, plainJson,
        reason:
            'the instrumented getSongs genre model must equal the plain one');
    expect(counter.writes, isEmpty, reason: 'a read path must not write');
    if (expectBounded) {
      // favorites + the genre rollup + the paged id query + the page's rows.
      expect(counter.selects.length, lessThanOrEqualTo(5),
          reason: 'getSongs genre must issue a bounded number of queries');
      expect(fullRow.length, lessThanOrEqualTo(1),
          reason: 'getSongs genre must read full rows for the page only');
      expect(counter.totalRows, lessThanOrEqualTo(30),
          reason: 'a size-5 page must not read more than a page of rows '
              '(plus the rollup lookups)');
    }

    await instrumented.close();
  });
}

/// A drift [QueryInterceptor] that records every statement the executor runs.
///
/// `selects` holds one entry per SELECT (SQL text + returned row count),
/// [totalRows] the sum of those row counts, and [localSongsSelects] the
/// statements that read the raw `local_songs` table — the full-table-load
/// signal. Writes and batches are counted separately so a read path that
/// silently writes cannot pass as bounded.
class _CountingInterceptor extends QueryInterceptor {
  final List<({String sql, int rows})> selects = [];
  final List<String> writes = [];
  int batches = 0;

  int get totalRows => selects.fold(0, (sum, entry) => sum + entry.rows);

  List<String> get localSongsSelects => selects
      .where((entry) => entry.sql.contains('local_songs'))
      .map((entry) => entry.sql)
      .toList();

  /// Full-row reads of `local_songs` — the full-table-load signal. A select
  /// whose projection is only the `uuid` column (the id-level draw queries
  /// getSongs and getRandomSongs use) is not a full-row read and is excluded.
  List<({String sql, int rows})> get fullRowLocalSongsSelects => selects
      .where(
        (entry) =>
            entry.sql.contains('local_songs') &&
            !RegExp(r'^SELECT\s+"?uuid"?\s+FROM', caseSensitive: false)
                .hasMatch(entry.sql.trim()),
      )
      .toList();

  void reset() {
    selects.clear();
    writes.clear();
    batches = 0;
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    selects.add((sql: statement, rows: rows.length));
    return rows;
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    writes.add('CUSTOM: $statement');
    return executor.runCustom(statement, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    batches++;
    writes.addAll(statements.statements.map((sql) => 'BATCH: $sql'));
    return executor.runBatched(statements);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add('INSERT: $statement');
    return executor.runInsert(statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add('UPDATE: $statement');
    return executor.runUpdate(statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add('DELETE: $statement');
    return executor.runDelete(statement, args);
  }
}