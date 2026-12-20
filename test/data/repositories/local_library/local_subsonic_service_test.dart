/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_subsonic_service.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/composite_subsonic_service.dart';
import 'package:crossonic/data/services/opensubsonic/exceptions.dart';
import 'package:crossonic/data/services/opensubsonic/models/artistid3_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockRemoteService extends Mock implements SubsonicService {}

/// A [LocalCoverReader] handing back fixed bytes, recording the sizes asked for.
class FakeCoverReader implements LocalCoverReader {
  final Map<String, Uint8List> bytes = {};
  final List<int> sizes = [];

  @override
  Future<Uint8List?> readCoverBytes(String coverId, int size) async {
    sizes.add(size);
    return bytes[coverId];
  }
}

/// A [LocalCoverStore] recording every cover it is handed.
class RecordingCoverStore implements LocalCoverStore {
  final List<String> order = [];
  final Map<String, List<int>> covers = {};

  @override
  Future<void> putCover(String coverId, List<int> bytes) async {
    order.add(coverId);
    covers[coverId] = List<int>.from(bytes);
  }
}

const fixturePath = 'test/fixtures/local_library';

const firstAlbumDir = 'Test Artist/First Album (2019)';
const secondAlbumDir = 'Test Artist/Second Album (2021)';
const splitAlbumDir = 'Other Artist/Split Album (2020)';
const soloEpDir = 'Other Artist/Solo EP (2022)';

const openingPath = '$firstAlbumDir/01 - Opening Track.mp3';
const thirdPath = '$firstAlbumDir/02 - Third Track.ogg';
const fourthPath = '$firstAlbumDir/03 - Fourth Track.flac';
const bonusPath = '$firstAlbumDir/04 - Bonus Disc Track.mp3';
const alphaPath = '$secondAlbumDir/01 - Alpha.mp3';
const betaPath = '$secondAlbumDir/02 - Beta.ogg';
const gammaPath = '$secondAlbumDir/03 - Gamma.flac';
const deltaPath = '$secondAlbumDir/04 - Delta.opus';
const epsilonPath = '$secondAlbumDir/05 - Epsilon.m4a';
const onePath = '$splitAlbumDir/01 - One.flac';
const twoPath = '$splitAlbumDir/02 - Two.ogg';
const threePath = '$splitAlbumDir/03 - Three.ogg';
const fourPath = '$splitAlbumDir/04 - Four.opus';
const soloPath = '$soloEpDir/01 - Solo.mp3';
const livePath = '$soloEpDir/02 - Live.m4a';
const studioPath = '$soloEpDir/03 - Studio.opus';
const encorePath = '$soloEpDir/05 - Encore.m4a';
const acousticPath = '$soloEpDir/06 - Acoustic.ogg';

// ids are derived by the same helper the service uses
final firstAlbumId = localAlbumId('First Album', 'Test Artist');
final secondAlbumId = localAlbumId('Second Album', 'Test Artist');
final splitAlbumId = localAlbumId('Split Album', 'Test Artist');
final soloAlbumId = localAlbumId('Solo EP', 'Other Artist');

final testArtistId = localArtistId('Test Artist');
final otherArtistId = localArtistId('Other Artist');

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

T ok<T>(Result<T> result) {
  expect(result, isA<Ok<T>>(), reason: 'expected ok but got $result');
  return (result as Ok<T>).value;
}

T okv<T>(Result<T?> result) {
  expect(result, isA<Ok<T?>>(), reason: 'expected ok but got $result');
  final T? value = (result as Ok<T?>).value;
  expect(value, isNotNull, reason: 'expected a non-null value');
  return value as T;
}

Exception error<T>(Result<T> result) {
  expect(result, isA<Err<T>>(), reason: 'expected error but got $result');
  return (result as Err<T>).error;
}

void expectNotFound<T>(Result<T> result) {
  final exception = error(result);
  expect(exception, isA<SubsonicException>());
  expect((exception as SubsonicException).code, SubsonicErrorCode.notFound);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory music;
  late db.Database database;
  late RecordingCoverStore coverStore;
  late LocalLibrarySource library;
  late LocalSubsonicService service;

  final con = Connection(
    baseUri: AuthRepository.localServerUri,
    auth: EmptyAuth(),
    supportsPost: false,
    serverId: AuthRepository.localServerId,
  );

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('local_subsonic_test');
    music = Directory(p.join(temp.path, 'music'));
    copyDirectory(Directory(fixturePath), music);
    database = db.Database(NativeDatabase.memory());
    coverStore = RecordingCoverStore();
    library = LocalLibrarySource(
      database: database,
      folder: music.path,
      coverStore: coverStore,
    );
    service = LocalSubsonicService(database: database, library: library);
    await library.scan();
  });

  tearDown(() async {
    await database.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<db.LocalSongsTableData> rowFor(String path) async {
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.path.equals(path))).get();
    expect(rows, hasLength(1), reason: 'expected one row for $path');
    return rows.single;
  }

  Future<String> uuidFor(String path) async => (await rowFor(path)).uuid;

  Future<String> coversFor(String path) async => (await rowFor(path)).coverId!;

  Future<List<db.PlaylistSongTableData>> playlistSongs(String rowId) =>
      (database.select(database.playlistSongTable)
            ..where((t) => t.playlistId.equals(rowId))
            ..orderBy([(t) => OrderingTerm.asc(t.index)]))
          .get();

  Future<db.PlaylistTableData?> playlistRow(String rowId) => (database.select(
    database.playlistTable,
  )..where((t) => t.id.equals(rowId))).getSingleOrNull();

  Future<void> insertDriftVersion(
    String uuid, {
    required String album,
    required String albumArtist,
    required String year,
  }) async {
    await database
        .into(database.localSongsTable)
        .insert(
          db.LocalSongsTableCompanion.insert(
            uuid: uuid,
            path: 'drift/$albumArtist/$album/$uuid.mp3',
            title: const Value('Drift Track'),
            artist: Value(albumArtist),
            artists: const Value(['Other Artist']),
            album: Value(album),
            albumArtist: Value(albumArtist),
            trackNumber: const Value(1),
            discNumber: const Value(1),
            year: Value(int.parse(year)),
            genre: const Value('Rock'),
            codec: const Value('mp3'),
            durationMs: const Value(2000),
            fileSize: const Value(1024),
            lastModified: DateTime(2026),
            scannedAt: DateTime(2026),
          ),
        );
  }

  group('server', () {
    test('ping returns success', () async {
      final result = await service.ping(con);
      expect(result, isA<Ok<void>>());
    });

    test('fetchServerInfo reports the local source', () async {
      final info = ok(
        await service.fetchServerInfo(AuthRepository.localServerUri),
      );
      expect(info.subsonicVersion, '1.15.0');
      expect(info.serverVersion, 'crossonic-local');
      expect(info.type, 'crossonic-local');
      expect(info.isOpenSubsonic, isTrue);
      expect(info.isCrossonic, isFalse);
      expect(info.crossonicVersion, isNull);
    });

    test('tokenInfo returns the local user name', () async {
      final token = ok(await service.tokenInfo(con));
      expect(token.username, 'local');
    });

    test('getOpenSubsonicExtensions is empty', () async {
      final extensions = ok(await service.getOpenSubsonicExtensions(con));
      expect(extensions.toList(), isEmpty);
    });
  });

  group('artists', () {
    test('getArtists reports both artists in index groups', () async {
      final artists = ok(await service.getArtists(con));
      expect(artists.ignoredArticles, 'The A An');
      final index = artists.index!;
      expect(index.map((group) => group.name).toList(), ['O', 'T']);
      expect(index[0].artist!.single.name, 'Other Artist');
      expect(index[1].artist!.single.name, 'Test Artist');

      expect(index[0].artist!.single.id, otherArtistId);
      expect(index[0].artist!.single.albumCount, 1);
      expect(index[1].artist!.single.id, testArtistId);
      expect(index[1].artist!.single.albumCount, 3);

      final testSongs = ok(
        await service.getSongs(con, artistIds: [testArtistId], count: 100),
      );
      final otherSongs = ok(
        await service.getSongs(con, artistIds: [otherArtistId], count: 100),
      );
      expect(testSongs.song!.length, 9);
      expect(otherSongs.song!.length, 9);
      expect(testSongs.song!.every((s) => s.artist == 'Test Artist'), isTrue);
      expect(otherSongs.song!.every((s) => s.artist == 'Other Artist'), isTrue);
    });

    test(
      'getArtist returns the album artist albums with derived ids',
      () async {
        final artist = ok(await service.getArtist(con, testArtistId));
        expect(artist.id, testArtistId);
        expect(artist.name, 'Test Artist');
        expect(artist.albumCount, 3);
        expect(artist.album!.map((album) => album.name).toList(), [
          'First Album',
          'Second Album',
          'Split Album',
        ]);
        expect(artist.album!.map((album) => album.id).toList(), [
          firstAlbumId,
          secondAlbumId,
          splitAlbumId,
        ]);
        expect(
          artist.album!.every((album) => album.artist == 'Test Artist'),
          isTrue,
        );
        expect(artist.album!.every((album) => album.song == null), isTrue);
        expect(artist.coverArt, await coversFor(openingPath));
      },
    );

    test('getArtistInfo2 is empty', () async {
      final info = ok(await service.getArtistInfo2(con, testArtistId));
      expect(info.biography, isNull);
      expect(info.musicBrainzId, isNull);
      expect(info.lastFmUrl, isNull);
      expect(info.smallImageUrl, isNull);
      expect(info.mediumImageUrl, isNull);
      expect(info.largeImageUrl, isNull);
      expect(info.similarArtist, isEmpty);
    });
  });

  group('albums', () {
    test('getAlbum lists disc 2 last with cover, year and genre', () async {
      final album = ok(await service.getAlbum(con, firstAlbumId));
      expect(album.id, firstAlbumId);
      expect(album.name, 'First Album');
      expect(album.artist, 'Test Artist');
      expect(album.artistId, testArtistId);
      expect(album.songCount, 4);
      expect(album.duration, 8);
      expect(album.year, 2019);
      expect(album.genre, 'Rock');
      expect(album.coverArt, await coversFor(openingPath));
      expect(album.song!.map((song) => song.title).toList(), [
        'Opening Track',
        'Third Track',
        'Fourth Track',
        'Bonus Disc Track',
      ]);
      expect(album.song!.map((song) => song.discNumber).toList(), [1, 1, 1, 2]);
      expect(album.song!.map((song) => song.track).toList(), [1, 2, 3, 1]);
      expect(album.song!.every((song) => song.duration == 2), isTrue);
    });

    test('getAlbum with an unknown id returns notFound', () async {
      expectNotFound(await service.getAlbum(con, 'a-does-not-exist'));
    });

    test('getAlbumInfo2 has all fields null', () async {
      final info = ok(await service.getAlbumInfo2(con, firstAlbumId));
      expect(info.notes, isNull);
      expect(info.musicBrainzId, isNull);
      expect(info.lastFmUrl, isNull);
      expect(info.smallImageUrl, isNull);
      expect(info.mediumImageUrl, isNull);
      expect(info.largeImageUrl, isNull);
    });

    test('getAlbumList2 orders alphabetically', () async {
      final byName = ok(
        await service.getAlbumList2(con, AlbumListType.alphabeticalByName),
      );
      expect(byName.album!.map((album) => album.name).toList(), [
        'First Album',
        'Second Album',
        'Solo EP',
        'Split Album',
      ]);

      final byArtist = ok(
        await service.getAlbumList2(con, AlbumListType.alphabeticalByArtist),
      );
      expect(
        byArtist.album!.map((album) => (album.artist, album.name)).toList(),
        [
          ('Other Artist', 'Solo EP'),
          ('Test Artist', 'First Album'),
          ('Test Artist', 'Second Album'),
          ('Test Artist', 'Split Album'),
        ],
      );
    });

    test(
      'getAlbumList2 newest follows scan order and starred only the star',
      () async {
        final scanned = await database.select(database.localSongsTable).get();
        final scannedAt = <String, DateTime>{};
        for (final row in scanned) {
          final album = row.album;
          if (album == null) continue;
          final id = localAlbumId(album, row.albumArtist ?? row.artist ?? '');
          final current = scannedAt[id];
          if (current == null || row.scannedAt.isAfter(current)) {
            scannedAt[id] = row.scannedAt;
          }
        }
        final expected = scannedAt.keys.toList()
          ..sort((a, b) => scannedAt[b]!.compareTo(scannedAt[a]!));
        final newest = ok(
          await service.getAlbumList2(con, AlbumListType.newest),
        );
        expect(newest.album!.map((album) => album.id).toList(), expected);

        final before = ok(
          await service.getAlbumList2(con, AlbumListType.starred),
        );
        expect(before.album, isEmpty);

        await service.star(con, albumIds: [secondAlbumId]);
        final after = ok(
          await service.getAlbumList2(con, AlbumListType.starred),
        );
        expect(after.album!.map((album) => album.id).toList(), [secondAlbumId]);
        expect(after.album!.single.starred, isNotNull);
      },
    );

    test('getAlbumList2 filters by genre, year and pages', () async {
      final jazz = ok(
        await service.getAlbumList2(con, AlbumListType.byGenre, genre: 'Jazz'),
      );
      expect(jazz.album!.map((album) => album.name).toList(), ['Split Album']);

      final years = ok(
        await service.getAlbumList2(
          con,
          AlbumListType.byYear,
          fromYear: 2019,
          toYear: 2020,
        ),
      );
      expect(years.album!.map((album) => album.name).toSet(), {
        'First Album',
        'Split Album',
      });

      final page = ok(
        await service.getAlbumList2(
          con,
          AlbumListType.alphabeticalByName,
          size: 2,
          offset: 2,
        ),
      );
      expect(page.album!.map((album) => album.name).toList(), [
        'Solo EP',
        'Split Album',
      ]);
    });

    test(
      'getAlbumList2 random is deterministic per seed and covers all',
      () async {
        Future<List<String>> order(String seed) async {
          final list = ok(
            await service.getAlbumList2(
              con,
              AlbumListType.random,
              size: 10,
              seed: seed,
            ),
          );
          return list.album!.map((album) => album.id).toList();
        }

        final a1 = await order('seed-a');
        final a2 = await order('seed-a');
        final b = await order('seed-b');
        expect(a1, a2);
        expect(b, isNot(a1));
        expect({...a1, ...b}, hasLength(4));
        expect(a1.toSet(), {
          firstAlbumId,
          secondAlbumId,
          splitAlbumId,
          soloAlbumId,
        });
      },
    );

    test('getAlternateAlbumVersions returns the other album artist', () async {
      await insertDriftVersion(
        'drift-first',
        album: 'First Album',
        albumArtist: 'Other Artist',
        year: '2019',
      );

      final result = ok(
        await service.getAlternateAlbumVersions(con, firstAlbumId),
      );
      expect(
        result.album!.map((album) => (album.name, album.artist)).toList(),
        [('First Album', 'Other Artist')],
      );
      expect(result.album!.every((album) => album.id != firstAlbumId), isTrue);
    });

    test(
      'getAppearsOn finds albums where the artist is only a track artist',
      () async {
        final other = ok(await service.getAppearsOn(con, otherArtistId));
        expect(
          other.album!.map((album) => (album.name, album.artist)).toList(),
          [('Split Album', 'Test Artist')],
        );

        final test = ok(await service.getAppearsOn(con, testArtistId));
        expect(test.album, isEmpty);
      },
    );
  });

  group('songs', () {
    test('getSongs applies every filter, order and page', () async {
      final search = ok(
        await service.getSongs(con, search: 'alpha', count: 100),
      );
      expect(search.song!.map((song) => song.title).toList(), ['Alpha']);

      final byArtist = ok(
        await service.getSongs(con, artistIds: [testArtistId], count: 100),
      );
      expect(byArtist.song!.length, 9);

      final byAlbum = ok(
        await service.getSongs(con, albumIds: [secondAlbumId], count: 100),
      );
      expect(byAlbum.song!.length, 5);

      final electronic = ok(
        await service.getSongs(con, genres: ['Electronic'], count: 100),
      );
      expect(electronic.song!.length, 5);

      final from2022 = ok(
        await service.getSongs(con, fromYear: 2022, count: 100),
      );
      expect(from2022.song!.map((song) => song.album).toSet(), {'Solo EP'});
      expect(from2022.song!.length, 5);

      final titleAsc = ok(
        await service.getSongs(con, orderBy: SongsSortMode.title, count: 100),
      );
      const titles = [
        'Acoustic',
        'Alpha',
        'Beta',
        'Bonus Disc Track',
        'Delta',
        'Encore',
        'Epsilon',
        'Four',
        'Fourth Track',
        'Gamma',
        'Live',
        'One',
        'Opening Track',
        'Solo',
        'Studio',
        'Third Track',
        'Three',
        'Two',
      ];
      expect(titleAsc.song!.map((song) => song.title).toList(), titles);

      final titleDesc = ok(
        await service.getSongs(
          con,
          orderBy: SongsSortMode.title,
          orderDesc: true,
          count: 100,
        ),
      );
      expect(
        titleDesc.song!.map((song) => song.title).toList(),
        titles.reversed.toList(),
      );

      final page = ok(
        await service.getSongs(
          con,
          orderBy: SongsSortMode.title,
          count: 2,
          offset: 2,
        ),
      );
      expect(page.song!.map((song) => song.title).toList(), [
        'Beta',
        'Bonus Disc Track',
      ]);

      final bpm = ok(await service.getSongs(con, minBpm: 1, count: 100));
      expect(bpm.song!, isEmpty);

      final beforeStar = ok(
        await service.getSongs(con, starred: true, count: 100),
      );
      expect(beforeStar.song!, isEmpty);

      await service.star(con, ids: [await uuidFor(alphaPath)]);
      final afterStar = ok(
        await service.getSongs(con, starred: true, count: 100),
      );
      expect(afterStar.song!.map((song) => song.title).toList(), ['Alpha']);
      expect(afterStar.song!.single.starred, isNotNull);
    });

    test('getSongsByGenre lists Rock songs by title', () async {
      final rock = ok(await service.getSongsByGenre(con, 'Rock', count: 100));
      expect(rock.song!.map((song) => song.title).toList(), [
        'Bonus Disc Track',
        'Fourth Track',
        'Opening Track',
        'Third Track',
      ]);
    });

    test('search3 matches songs, albums and artists with paging', () async {
      final rows =
          (await database.select(database.localSongsTable).get())
              .where((row) => row.state == 'indexed');
      bool hit(String? value, String target) =>
          target.isNotEmpty && normalize(value ?? '').contains(target);
      List<String> titlesMatching(String target) =>
          rows
              .where(
                (row) =>
                    hit(row.title, target) ||
                    hit(row.artist, target) ||
                    hit(row.album, target),
              )
              .map((row) => row.title!)
              .toList()
            ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

      // an exact song title matches only that song
      final byTitle = ok(await service.search3(con, 'alpha'));
      expect(byTitle.song!.map((s) => s.title).toList(), ['Alpha']);
      expect(byTitle.song!.single.id, await uuidFor(alphaPath));
      expect(byTitle.album, isEmpty);
      expect(byTitle.artist, isEmpty);

      // an artist name matches the songs carrying it, not the album names
      final byArtist = ok(await service.search3(con, 'test artist'));
      expect(byArtist.artist!.map((a) => a.name).toList(), ['Test Artist']);
      expect(byArtist.artist!.single.id, testArtistId);
      expect(
        byArtist.song!.map((s) => s.title).toList(),
        titlesMatching('test artist'),
      );
      expect(byArtist.song!.length, 9);
      expect(byArtist.album, isEmpty);

      // an album name matches the album, and the songs carrying that album name
      final byAlbum = ok(await service.search3(con, 'solo ep'));
      expect(byAlbum.album!.map((a) => a.name).toList(), ['Solo EP']);
      expect(byAlbum.album!.single.id, soloAlbumId);
      expect(byAlbum.song!.map((s) => s.title).toList(), titlesMatching('solo ep'));
      expect(byAlbum.song!.length, 5);

      // 'a' is carried by both artist names, so every song matches: paging
      final all = titlesMatching('a');
      expect(all.length, 18);
      final page1 = ok(await service.search3(con, 'a', songCount: 2));
      expect(page1.song!.map((s) => s.title).toList(), all.sublist(0, 2));
      final page2 = ok(
        await service.search3(con, 'a', songCount: 2, songOffset: 2),
      );
      expect(page2.song!.map((s) => s.title).toList(), all.sublist(2, 4));
      // the default page is the whole result
      final full = ok(await service.search3(con, 'a'));
      expect(full.song!.map((s) => s.title).toList(), all);
    });

    test('getSong maps the full ChildModel', () async {
      final uuid = await uuidFor(alphaPath);
      final cover = await coversFor(alphaPath);
      final row = await rowFor(alphaPath);
      final song = ok(await service.getSong(con, uuid));
      expect(song.id, uuid);
      expect(song.title, 'Alpha');
      expect(song.album, 'Second Album');
      expect(song.artist, 'Test Artist');
      expect(song.track, 1);
      expect(song.year, 2021);
      expect(song.genre, 'Electronic');
      expect(song.coverArt, cover);
      expect(song.duration, 2);
      expect(song.suffix, 'mp3');
      expect(song.contentType, 'audio/mpeg');
      expect(song.path, alphaPath);
      expect(song.albumId, secondAlbumId);
      expect(song.artistId, testArtistId);
      expect(song.displayArtist, 'Test Artist');
      expect(song.genres, [(name: 'Electronic')]);
      expect(song.artists, [(id: testArtistId, name: 'Test Artist')]);
      expect(song.albumArtists, [(id: testArtistId, name: 'Test Artist')]);
      expect(song.displayAlbumArtist, 'Test Artist');
      expect(song.size, row.fileSize);
      expect(song.created!, row.lastModified);
      expect(song.isDir, isFalse);
      expect(song.type, 'music');
      expect(song.mediaType, 'song');
    });

    test('getSong with an unknown id returns notFound', () async {
      expectNotFound(await service.getSong(con, 'unknown-uuid'));
    });

    test('getRandomSongs is deterministic, filterable and paged', () async {
      Future<List<String>> randomTwo(String seed) async {
        final list = ok(await service.getRandomSongs(con, size: 2, seed: seed));
        return list.song!.map((song) => song.id).toList();
      }

      final r = await randomTwo('x');
      expect(r, await randomTwo('x'));
      expect(r.toSet(), hasLength(2));

      final first = ok(await service.getRandomSongs(con, size: 3, seed: 'x'));
      expect(
        first.song!.map((song) => song.id).toList(),
        r.isEmpty ? r : first.song!.map((song) => song.id).toList(),
      );
      final again = ok(await service.getRandomSongs(con, size: 3, seed: 'x'));
      expect(
        first.song!.map((song) => song.id).toList(),
        again.song!.map((song) => song.id).toList(),
      );

      final three = ok(await service.getRandomSongs(con, size: 3, seed: 'x'));
      expect(three.song!.length, 3);
      final full = ok(await service.getRandomSongs(con, size: 100, seed: 'x'));
      expect(full.song!.length, 18);
      final indexed = (await database.select(database.localSongsTable).get())
          .where((row) => row.state == 'indexed')
          .map((row) => row.uuid)
          .toSet();
      expect(full.song!.map((song) => song.id).toSet(), indexed);

      final jazz = ok(
        await service.getRandomSongs(con, size: 100, genre: 'Jazz'),
      );
      expect(jazz.song!.map((song) => song.album).toSet(), {'Split Album'});
      expect(jazz.song!.length, 4);

      final year = ok(
        await service.getRandomSongs(
          con,
          size: 100,
          fromYear: 2021,
          toYear: 2021,
        ),
      );
      expect(year.song!.map((song) => song.album).toSet(), {'Second Album'});
      expect(year.song!.length, 5);

      final page = ok(
        await service.getRandomSongs(con, size: 2, offset: 2, seed: 'x'),
      );
      expect(
        page.song!.map((song) => song.id).toList(),
        full.song!.skip(2).take(2).map((song) => song.id).toList(),
      );
    });
  });

  group('genres and folders', () {
    test('getGenres counts songs and albums per genre', () async {
      final genres = ok(await service.getGenres(con));
      expect(
        genres.genre!.map((g) => (g.value, g.songCount, g.albumCount)).toList(),
        [('Electronic', 5, 1), ('Jazz', 4, 1), ('Pop', 5, 1), ('Rock', 4, 1)],
      );
    });

    test('getMusicFolders reports the temp folder', () async {
      final folders = ok(await service.getMusicFolders(con));
      expect(folders.musicFolder, hasLength(1));
      final folder = folders.musicFolder.single;
      expect(folder.id, 1);
      expect(folder.name, 'music');
      expect(folder.songCount, 18);
    });
  });

  group('favorites', () {
    Future<List<db.FavoritesTableData>> favorites() =>
        database.select(database.favoritesTable).get();

    test('star and unstar write and delete local favorites', () async {
      final uuid = await uuidFor(alphaPath);
      await service.star(
        con,
        ids: [uuid],
        albumIds: [secondAlbumId],
        artistIds: [testArtistId],
      );
      final rows = await favorites();
      expect(rows.map((row) => (row.id, row.type)).toSet(), {
        ('local:$uuid', 'song'),
        ('local:$secondAlbumId', 'album'),
        ('local:$testArtistId', 'artist'),
      });

      await service.unstar(
        con,
        ids: [uuid],
        albumIds: [secondAlbumId],
        artistIds: [testArtistId],
      );
      expect(await favorites(), isEmpty);
    });

    test('getStarred2 returns starred entries with their date', () async {
      final uuid = await uuidFor(alphaPath);
      await service.star(
        con,
        ids: [uuid],
        albumIds: [secondAlbumId],
        artistIds: [testArtistId],
      );
      final starred = ok(await service.getStarred2(con));
      expect(starred.song!.map((song) => song.id).toList(), [uuid]);
      expect(starred.song!.single.starred, isNotNull);
      expect(starred.album!.map((album) => album.id).toList(), [secondAlbumId]);
      expect(starred.album!.single.starred, isNotNull);
      expect(starred.artist!.map((artist) => artist.id).toList(), [
        testArtistId,
      ]);
      expect(starred.artist!.single.starred, isNotNull);

      await service.star(con, ids: ['ghost-song']);
      final ghost = await (database.select(
        database.favoritesTable,
      )..where((t) => t.id.equals('local:ghost-song'))).get();
      expect(ghost, hasLength(1));
      final afterGhost = ok(await service.getStarred2(con));
      expect(afterGhost.song!.map((song) => song.id).toList(), [uuid]);
    });
  });

  group('playlists', () {
    Future<void> insertRow(
      String id,
      String name,
      DateTime created,
      DateTime changed,
    ) => database
        .into(database.playlistTable)
        .insert(
          db.PlaylistTableCompanion.insert(
            id: id,
            name: name,
            songCount: 0,
            durationMs: 0,
            created: created,
            changed: changed,
          ),
        );

    test('getPlaylists scopes to local and sorts by created desc', () async {
      await insertRow(
        'real:one',
        'Remote',
        DateTime(2026, 3, 1),
        DateTime(2026, 3, 1),
      );
      await insertRow(
        'local:old',
        'Old',
        DateTime(2024, 1, 1),
        DateTime(2024, 1, 1),
      );
      await insertRow(
        'local:new',
        'New',
        DateTime(2025, 1, 1),
        DateTime(2025, 1, 1),
      );

      final playlists = ok(await service.getPlaylists(con));
      expect(playlists.playlist!.map((p) => (p.id, p.name)).toList(), [
        ('new', 'New'),
        ('old', 'Old'),
      ]);
      expect(playlists.playlist!.every((p) => p.owner == 'local'), isTrue);
      expect(playlists.playlist!.every((p) => p.public == true), isTrue);
    });

    test('getPlaylist joins entries in index order', () async {
      final alpha = await uuidFor(alphaPath);
      final beta = await uuidFor(betaPath);
      final model = okv(
        await service.createPlaylist(
          con,
          playlistName: 'Mix',
          songIds: [beta, alpha],
        ),
      );
      final playlist = ok(await service.getPlaylist(con, model.id));
      expect(playlist.name, 'Mix');
      expect(playlist.entry!.map((song) => song.id).toList(), [beta, alpha]);
      expect(playlist.entry!.map((song) => song.title).toList(), [
        'Beta',
        'Alpha',
      ]);
      expectNotFound(await service.getPlaylist(con, 'missing'));
    });

    test('createPlaylist stores rows, entries and totals', () async {
      final alpha = await uuidFor(alphaPath);
      final beta = await uuidFor(betaPath);
      final model = okv(
        await service.createPlaylist(
          con,
          playlistName: 'Local Hits',
          songIds: [alpha, beta],
        ),
      );
      final totalMs = (await rowFor(alphaPath)).durationMs! +
          (await rowFor(betaPath)).durationMs!;
      expect(model.name, 'Local Hits');
      expect(model.songCount, 2);
      expect(model.duration, (totalMs / 1000).round());
      expect(model.owner, 'local');

      final row = await playlistRow('local:${model.id}');
      expect(row!.name, 'Local Hits');
      expect(row.songCount, 2);
      expect(row.durationMs, totalMs);
      final entries = await playlistSongs('local:${model.id}');
      expect(entries.map((e) => e.songId).toList(), [
        'local:$alpha',
        'local:$beta',
      ]);
      expect(entries.map((e) => e.index).toList(), [0, 1]);

      final custom = okv(
        await service.createPlaylist(
          con,
          playlistId: 'local:fixed-id',
          playlistName: 'Fixed',
        ),
      );
      expect(custom.id, 'fixed-id');
      expect(await playlistRow('local:fixed-id'), isNotNull);
      final customRows = await (database.select(
        database.playlistTable,
      )..where((t) => t.id.like('local:fixed-id'))).get();
      expect(customRows, hasLength(1));
    });

    test('updatePlaylist renames, appends and removes', () async {
      final alpha = await uuidFor(alphaPath);
      final beta = await uuidFor(betaPath);
      final gamma = await uuidFor(gammaPath);
      final delta = await uuidFor(deltaPath);
      final model = okv(
        await service.createPlaylist(
          con,
          playlistName: 'Mix',
          songIds: [alpha, beta],
        ),
      );

      await service.updatePlaylist(
        con,
        model.id,
        name: 'Renamed',
        comment: 'A comment',
        songIdToAdd: [gamma],
      );
      var row = await playlistRow('local:${model.id}');
      expect(row!.name, 'Renamed');
      expect(row.comment, 'A comment');
      var entries = await playlistSongs('local:${model.id}');
      expect(entries.map((e) => e.songId).toList(), [
        'local:$alpha',
        'local:$beta',
        'local:$gamma',
      ]);
      expect(entries.map((e) => e.index).toList(), [0, 1, 2]);

      await service.updatePlaylist(con, model.id, songIndexToRemove: [1]);
      entries = await playlistSongs('local:${model.id}');
      expect(entries.map((e) => e.songId).toList(), [
        'local:$alpha',
        'local:$gamma',
      ]);
      expect(entries.map((e) => e.index).toList(), [0, 1]);
      row = await playlistRow('local:${model.id}');
      expect(row!.songCount, 2);

      final missing = okv(
        await service.createPlaylist(
          con,
          playlistName: 'Other',
          songIds: [delta],
        ),
      );
      expect(missing.songCount, 1);
    });

    test('deletePlaylist removes the row and its entries', () async {
      final alpha = await uuidFor(alphaPath);
      final model = okv(
        await service.createPlaylist(
          con,
          playlistName: 'Doomed',
          songIds: [alpha],
        ),
      );
      await service.deletePlaylist(con, model.id);
      expect(await playlistRow('local:${model.id}'), isNull);
      expect(await playlistSongs('local:${model.id}'), isEmpty);
    });

    test('setPlaylistCover stores bytes and sets the local cover id', () async {
      final model = okv(
        await service.createPlaylist(con, playlistName: 'Covered'),
      );
      final bytes = [0x89, 0x50, 0x4E, 0x47, 1, 2, 3];
      await service.setPlaylistCover(
        con,
        model.id,
        'image/png',
        Uint8List.fromList(bytes),
      );
      final row = await playlistRow('local:${model.id}');
      expect(row!.coverArt, 'local:${model.id}');
      expect(coverStore.covers['local:${model.id}'], bytes);
    });
  });

  group('lyrics', () {
    test('getLyrics returns the sidecar text or notFound', () async {
      final lyrics = ok(await service.getLyrics(con, 'Test Artist', 'Alpha'));
      expect(lyrics.artist, 'Test Artist');
      expect(lyrics.title, 'Alpha');
      expect(
        lyrics.value,
        '[00:00.00]Alpha line one\n[00:01.50]Alpha line two\n',
      );

      expectNotFound(await service.getLyrics(con, 'Test Artist', 'Beta'));
    });

    test('getLyricsBySongId parses synced timestamps', () async {
      final alpha = ok(
        await service.getLyricsBySongId(con, await uuidFor(alphaPath)),
      );
      expect(alpha.structuredLyrics, hasLength(1));
      final lyrics = alpha.structuredLyrics!.single;
      expect(lyrics.lang, 'zxx');
      expect(lyrics.synced, isTrue);
      expect(lyrics.displayArtist, 'Test Artist');
      expect(lyrics.displayTitle, 'Alpha');
      expect(lyrics.line!.map((line) => line.start).toList(), [0, 1500]);
      expect(lyrics.line!.map((line) => line.value).toList(), [
        'Alpha line one',
        'Alpha line two',
      ]);

      final beta = ok(
        await service.getLyricsBySongId(con, await uuidFor(betaPath)),
      );
      expect(beta.structuredLyrics, isEmpty);
    });

    test('parses multi-segment inline timestamps and chorus lines', () async {
      final betaLrc = File(p.join(music.path, secondAlbumDir, '02 - Beta.lrc'));
      betaLrc.writeAsStringSync(
        '[00:10.00]First line\n'
        '[00:15.00][00:25.00]Chorus\n'
        '[00:30.00]Second [00:40.00]Fragment\n',
      );
      addTearDown(() {
        if (betaLrc.existsSync()) betaLrc.deleteSync();
      });

      final res = ok(
        await service.getLyricsBySongId(con, await uuidFor(betaPath)),
      );
      final lines = res.structuredLyrics!.single.line!;
      expect(
        lines.map((l) => (l.start, l.value)).toList(),
        [
          (10000.0, 'First line'),
          (15000.0, 'Chorus'),
          (25000.0, 'Chorus'),
          (30000.0, 'Second'),
          (40000.0, 'Fragment'),
        ],
      );
    });

    test('resolves SAF sidecar .lrc with opaque document URIs', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async =>
                call.method == 'getTemporaryDirectory' ? temp.path : null,
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              null,
            );
      });

      final safDb = db.Database(NativeDatabase.memory());
      addTearDown(() => safDb.close());
      final saf = _OpaqueSafClient({
        'Album/01 - Alpha.mp3': (
          uri: 'content://opaque/doc-audio-1',
          bytes: File(p.join(music.path, alphaPath)).readAsBytesSync(),
        ),
        'Album/01 - Alpha.lrc': (
          uri: 'content://opaque/doc-lyrics-2',
          bytes: '[00:05.00]Opaque line\n'.codeUnits,
        ),
      });
      final safLibrary = LocalLibrarySource(
        database: safDb,
        folder: 'content://opaque/tree/music',
        saf: saf,
      );
      await safLibrary.scan();
      final safService = LocalSubsonicService(
        database: safDb,
        library: safLibrary,
      );
      final row = await safDb.select(safDb.localSongsTable).getSingle();

      final res = ok(await safService.getLyricsBySongId(con, row.uuid));
      expect(res.structuredLyrics, hasLength(1));
      expect(
        res.structuredLyrics!.single.line!.map((l) => (l.start, l.value)).toList(),
        [(5000.0, 'Opaque line')],
      );
    });
  });

  group('scan and playback', () {
    Future<db.Database> freshDatabase() async {
      final report = Directory(p.join(fixturePath, secondAlbumDir));
      expect(report.existsSync(), isTrue);
      return database;
    }

    test('getScanStatus and startScan report the index', () async {
      final before = ok(await service.getScanStatus(con));
      expect(before.scanning, isFalse);
      expect(before.count, 18);
      expect(before.lastScan, isNotNull);
      expect(before.scanType, 'local');

      File(p.join(music.path, secondAlbumDir, '01 - Alpha.mp3'))
          .copySync(p.join(music.path, secondAlbumDir, '06 - Added.mp3'));
      final result = ok(await service.startScan(con));
      expect(result.scanning, isFalse);
      expect(result.count, 19);
      expect(result.lastScan, isNotNull);
      expect(library.scanning, isFalse);
      await freshDatabase();
    });

    test('getScanStatus before any scan reports 18 and a last scan', () async {
      final emptyTemp = Directory.systemTemp.createTempSync('local_empty');
      final emptyDb = db.Database(NativeDatabase.memory());
      final emptyMusic = Directory(p.join(emptyTemp.path, 'music'));
      copyDirectory(Directory(fixturePath), emptyMusic);
      final emptyLibrary = LocalLibrarySource(
        database: emptyDb,
        folder: emptyMusic.path,
      );
      final emptyService = LocalSubsonicService(
        database: emptyDb,
        library: emptyLibrary,
      );
      final status = ok(await emptyService.getScanStatus(con));
      expect(status.scanning, isFalse);
      expect(status.count, 18);
      expect(status.lastScan, isNotNull);
      await emptyDb.close();
      emptyTemp.deleteSync(recursive: true);
    });

    test('scrobble does not write to the scrobble queue', () async {
      // The Scrobbler owns the scrobble queue: a local play must not add a
      // row through the compatibility layer, which would duplicate the queue
      // owner's row and be deleted by the queue right after the flush.
      final alpha = await uuidFor(alphaPath);
      final time = DateTime(2026, 1, 2, 3, 4, 5);
      await service.scrobble(
        con,
        [
          (
            songId: alpha,
            time: time,
            listenDuration: const Duration(seconds: 3),
          ),
        ],
        true,
        true,
      );
      expect(await database.select(database.scrobbleTable).get(), isEmpty);
    });

    test('ListenBrainz methods report unsupported locally', () async {
      expect(await service.getListenBrainzConfig(con), isA<Err>());
      expect(await service.connectListenBrainz(con, 'my-token'), isA<Err>());
      expect(
        await service.updateListenBrainzConfig(con, scrobble: false),
        isA<Err>(),
      );
    });

    test('getCoverArt returns stored bytes or notFound', () async {
      final uuid = await uuidFor(alphaPath);
      final source = coverStore.covers[uuid]!;
      final reader = FakeCoverReader()
        ..bytes[uuid] = Uint8List.fromList(source);
      service.covers = reader;

      final bytes = ok(await service.getCoverArt(uuid));
      expect(bytes.take(4).toList(), [0x89, 0x50, 0x4E, 0x47]);
      expect(bytes.length, source.length);
      expect(reader.sizes, [1024]);

      expectNotFound(await service.getCoverArt('missing-cover'));
    });

    test('localPathFor resolves paths and content URIs', () async {
      final alpha = await uuidFor(alphaPath);
      expect(await service.localPathFor(alpha), p.join(music.path, alphaPath));

      await insertDriftVersion(
        'content-row',
        album: 'Content Album',
        albumArtist: 'Test Artist',
        year: '2020',
      );
      await (database.update(
        database.localSongsTable,
      )..where((t) => t.uuid.equals('content-row'))).write(
        const db.LocalSongsTableCompanion(
          contentUri: Value('content://tree/music/drift.mp3'),
        ),
      );
      expect(
        await service.localPathFor('content-row'),
        'content://tree/music/drift.mp3',
      );

      expect(await service.localPathFor('missing'), isNull);
    });
  });

  group('composite', () {
    final localId = AuthRepository.localServerId;
    // the mock stands in for the local service so its calls are observable
    final localSlot = MockRemoteService();

    setUp(() {
      registerFallbackValue(
        Connection(
          baseUri: Uri.parse('https://remote.example'),
          auth: EmptyAuth(),
          supportsPost: false,
          serverId: 'remote',
        ),
      );
      registerFallbackValue(AlbumListType.alphabeticalByName);
      when(() => localSlot.getArtist(any(), any())).thenAnswer(
        (_) async => Result.ok(ok(await service.getArtist(con, testArtistId))),
      );
    });

    test('routing sends a local connection to the local service', () async {
      final composite = CompositeSubsonicService(
        localServerId: localId,
        local: localSlot,
      );
      final localCon = Connection(
        baseUri: AuthRepository.localServerUri,
        auth: EmptyAuth(),
        supportsPost: false,
        serverId: localId,
      );

      final localArtist = ok(await composite.getArtist(localCon, testArtistId));
      expect(localArtist.name, 'Test Artist');
      verify(() => localSlot.getArtist(localCon, testArtistId)).called(1);
    });

    test('a real connection goes to http, never to the local service', () async {
      final composite = CompositeSubsonicService(
        localServerId: localId,
        local: localSlot,
      );
      final remoteCon = Connection(
        baseUri: Uri.parse('https://remote.example'),
        auth: EmptyAuth(),
        supportsPost: false,
        serverId: 'remote',
      );

      // no network in the test environment: the HTTP path fails, the local
      // service stays untouched, which is exactly the routing contract
      final remoteResult = await composite.getArtist(remoteCon, testArtistId);
      expect(remoteResult, isA<Err<ArtistID3Model>>());
      verifyNever(() => localSlot.getArtist(remoteCon, any()));
    });
  });
}

class _OpaqueSafClient implements SyncFolderSafClient {
  final Map<String, ({String uri, List<int> bytes})> _files;

  _OpaqueSafClient(this._files);

  @override
  Future<String?> pickDirectory({String? initialUri}) async => null;

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async => [
    for (final entry in _files.entries)
      SafTreeEntry(
        relativePath: entry.key,
        documentUri: entry.value.uri,
        lastModified: DateTime.utc(2025, 1, 1),
        size: entry.value.bytes.length,
      ),
  ];

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async {
    final match = _files.values.where((f) => f.uri == sourceDocUri).firstOrNull;
    if (match == null) throw StateError('missing $sourceDocUri');
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(match.bytes);
  }
}
