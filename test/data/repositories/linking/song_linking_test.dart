/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/tag_bytes_writer.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

const fixturePath = 'test/fixtures/local_library';

const secondAlbumDir = 'Test Artist/Second Album (2021)';
const alphaPath = '$secondAlbumDir/01 - Alpha.mp3';
const betaPath = '$secondAlbumDir/02 - Beta.ogg';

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

/// Builds a server [ChildModel]; every field the fixture does not care about is
/// left null.
ChildModel serverChild({
  required String id,
  required String? artist,
  required String? album,
  required String title,
  required int? duration,
  int? year,
  String? genre,
  int? track,
}) => ChildModel(
  id: id,
  parent: null,
  isDir: false,
  title: title,
  album: album,
  artist: artist,
  track: track,
  year: year,
  genre: genre,
  coverArt: null,
  size: null,
  contentType: null,
  suffix: null,
  transcodedContentType: null,
  transcodedSuffix: null,
  duration: duration,
  bitRate: null,
  bitDepth: null,
  samplingRate: null,
  channelCount: null,
  path: null,
  isVideo: null,
  userRating: null,
  averageRating: null,
  playCount: null,
  discNumber: null,
  created: null,
  starred: null,
  albumId: null,
  artistId: null,
  type: null,
  mediaType: null,
  bookmarkPosition: null,
  originalWidth: null,
  originalHeight: null,
  played: null,
  bpm: null,
  comment: null,
  sortName: null,
  musicBrainzId: null,
  genres: null,
  artists: null,
  displayArtist: null,
  albumArtists: null,
  displayAlbumArtist: null,
  contributors: null,
  displayComposer: null,
  moods: null,
  replayGain: null,
  explicitStatus: null,
  originalReleaseDate: null,
  releaseDate: null,
);

/// The server fixture: a song that matches (srv-1), a server-only song
/// (srv-3), a duration near-miss (srv-4) and the Beta file (srv-5).
List<ChildModel> fixtureServerResponse() => [
  serverChild(
    id: 'srv-1',
    artist: 'Test Artist',
    album: 'Second Album',
    title: 'Alpha',
    duration: 2,
    year: 2022,
    genre: 'Synth',
    track: 9,
  ),
  serverChild(
    id: 'srv-3',
    artist: 'Nobody',
    album: 'Nowhere',
    title: 'Ghost',
    duration: 2,
  ),
  serverChild(
    id: 'srv-4',
    artist: 'Test Artist',
    album: 'Second Album',
    title: 'Alpha',
    duration: 3,
  ),
  serverChild(
    id: 'srv-5',
    artist: 'Test Artist',
    album: 'Second Album',
    title: 'Beta',
    duration: 2,
  ),
];

/// The same recording as srv-1 in a different spelling: the key normalizes
/// case and surrounding whitespace on both sides.
List<ChildModel> caseVariantResponse() => [
  serverChild(
    id: 'srv-2',
    artist: 'TEST ARTIST',
    album: 'second album',
    title: '  Alpha  ',
    duration: 2,
  ),
];

/// The [Song] the sync writer embeds, in the shape [sync_library_writer_test]
/// uses.
Song songFor(int track) {
  const titles = {1: 'Alpha', 2: 'Beta', 3: 'Gamma', 4: 'Delta', 5: 'Epsilon'};
  const suffixes = {1: 'mp3', 2: 'ogg', 3: 'flac', 4: 'opus', 5: 'm4a'};
  return Song(
    id: 'srvA:42',
    coverId: '',
    title: titles[track]!,
    displayArtist: 'Test Artist',
    artists: const [(id: 'artist-1', name: 'Test Artist')],
    album: const (id: 'album-1', name: 'Second Album'),
    genres: const ['Electronic'],
    duration: null,
    bpm: null,
    trackNr: track,
    discNr: 1,
    trackGain: null,
    albumGain: null,
    fallbackGain: null,
    originalDate: null,
    releaseDate: Date(year: 2021),
    contentType: null,
    sampleRate: null,
    bitDepth: null,
    bitRate: null,
    suffix: suffixes[track],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory music;
  late db.Database database;
  late SongRepository songs;
  late SongLinkRepository links;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('song_linking_test');
    music = Directory(p.join(temp.path, 'music'));
    copyDirectory(Directory(fixturePath), music);
    database = db.Database(NativeDatabase.memory());
    final auth = MockAuthRepository();
    final favorites = FavoritesRepository(
      auth: auth,
      subsonic: MockSubsonicService(),
      database: database,
    );
    songs = SongRepository(db: database, favorites: favorites);
    links = SongLinkRepository(database: database);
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

  Future<List<db.SongLinksTableData>> allLinks() =>
      database.select(database.songLinksTable).get();

  Future<void> index() => LocalLibraryScanner(
    database: database,
    source: FileSystemTreeSource(music.path),
  ).scan();

  test('server songs that match local tags create link rows', () async {
    await index();
    final alphaUuid = await uuidFor(alphaPath);
    final betaUuid = await uuidFor(betaPath);

    await songs.songsFromChildModels(fixtureServerResponse(), serverId: 'srvA');

    final rows = await allLinks();
    final byServerId = {
      for (final row in rows) '${row.serverConfigId}:${row.serverSongId}': row,
    };
    expect(byServerId['srvA:srv-1']!.localUuid, alphaUuid);
    expect(byServerId['srvA:srv-5']!.localUuid, betaUuid);
    expect(byServerId.containsKey('srvA:srv-3'), isFalse);
    expect(byServerId.containsKey('srvA:srv-4'), isFalse);

    expect(await links.linkedLocalUuids(), {alphaUuid, betaUuid});
  });

  test('the key normalizes case and whitespace on the server side', () async {
    await index();
    final alphaUuid = await uuidFor(alphaPath);

    await songs.songsFromChildModels(caseVariantResponse(), serverId: 'srvA');

    final rows = await allLinks();
    expect(rows, hasLength(1));
    expect(rows.single.localUuid, alphaUuid);
    expect(rows.single.serverSongId, 'srv-2');
  });

  test('duplicate server recordings keep one link per file and server', () async {
    await index();
    final alphaUuid = await uuidFor(alphaPath);

    await songs.songsFromChildModels(fixtureServerResponse(), serverId: 'srvA');
    await songs.songsFromChildModels([
      serverChild(
        id: 'srv-1b',
        artist: 'Test Artist',
        album: 'Second Album',
        title: 'Alpha',
        duration: 2,
      ),
    ], serverId: 'srvA');

    final alphaLinks = (await allLinks())
        .where((row) => row.localUuid == alphaUuid)
        .toList();
    expect(alphaLinks, hasLength(1));
    expect(alphaLinks.single.serverSongId, 'srv-1b');
  });

  test('the link survives a rescan', () async {
    await index();
    final alphaUuid = await uuidFor(alphaPath);
    final betaUuid = await uuidFor(betaPath);
    await songs.songsFromChildModels(fixtureServerResponse(), serverId: 'srvA');

    await index();

    final rows = await allLinks();
    expect(rows, hasLength(2));
    final byServerId = {
      for (final row in rows) '${row.serverConfigId}:${row.serverSongId}': row,
    };
    expect(byServerId['srvA:srv-1']!.localUuid, alphaUuid);
    expect(byServerId['srvA:srv-5']!.localUuid, betaUuid);
    expect(await links.linkedLocalUuids(), {alphaUuid, betaUuid});
  });

  test('a row indexed before the match key existed is backfilled on scan',
      () async {
    await index();
    final alphaUuid = await uuidFor(alphaPath);

    // the upgrade state: v16 rows have no key and no link row, and the file
    // is unchanged, so the scan skips the file itself
    await (database.update(database.localSongsTable)
          ..where((t) => t.uuid.equals(alphaUuid)))
        .write(const db.LocalSongsTableCompanion(
          matchKey: Value(null),
          serverSongId: Value('srvA:77'),
        ));

    await index();

    final row = await rowFor(alphaPath);
    expect(row.matchKey, isNotNull);
    expect(
      await links.localUuidForServerSong('srvA', '77'),
      alphaUuid,
    );
  });

  test('a vanished file takes its link with it', () async {
    await index();
    await songs.songsFromChildModels(fixtureServerResponse(), serverId: 'srvA');
    expect(await allLinks(), hasLength(2));

    File(p.join(music.path, betaPath)).deleteSync();
    await index();

    final rows = await allLinks();
    expect(rows, hasLength(1));
    expect(rows.single.serverSongId, 'srv-1');
  });

  test('the local surface never links', () async {
    await index();

    await songs.songsFromChildModels(fixtureServerResponse());

    expect(await allLinks(), isEmpty);
  });

  test('rekey on metadata change touches only the affected row', () async {
    await index();
    final betaFile = File(p.join(music.path, betaPath));
    final betaUuid = await uuidFor(betaPath);

    final before = {
      for (final row in await database.select(database.localSongsTable).get())
        row.uuid: row.matchKey,
    };

    final updated = embedSongTagsBytes(
      betaFile.readAsBytesSync(),
      Song(
        id: 'x',
        coverId: '',
        title: 'Beta Two',
        displayArtist: 'Test Artist',
        artists: const [(id: 'artist-1', name: 'Test Artist')],
        album: const (id: 'album-1', name: 'Second Album'),
        genres: const ['Electronic'],
        duration: null,
        bpm: null,
        trackNr: 2,
        discNr: 1,
        trackGain: null,
        albumGain: null,
        fallbackGain: null,
        originalDate: null,
        releaseDate: Date(year: 2021),
        contentType: null,
        sampleRate: null,
        bitDepth: null,
        bitRate: null,
        suffix: 'ogg',
      ),
    );
    betaFile.writeAsBytesSync(updated);
    betaFile.setLastModifiedSync(DateTime(2025, 6, 1, 8, 30));

    await index();

    final after = {
      for (final row in await database.select(database.localSongsTable).get())
        row.uuid: row.matchKey,
    };
    expect(after[betaUuid], isNot(before[betaUuid]));
    for (final entry in before.entries) {
      if (entry.key == betaUuid) continue;
      expect(after[entry.key], entry.value, reason: entry.key);
    }

    await songs.songsFromChildModels([
      serverChild(
        id: 'srv-beta-two',
        artist: 'Test Artist',
        album: 'Second Album',
        title: 'Beta Two',
        duration: 2,
      ),
    ], serverId: 'srvA');

    final rows = await allLinks();
    expect(rows, hasLength(1));
    expect(rows.single.localUuid, betaUuid);
    expect(rows.single.serverSongId, 'srv-beta-two');
  });

  test('the match lookup is indexed', () async {
    await index();

    final plan = await database
        .customSelect(
          "EXPLAIN QUERY PLAN SELECT uuid FROM local_songs WHERE match_key = 'x' LIMIT 1",
        )
        .get();
    final detail = plan.map((row) => row.data.values.join(' ')).join('\n');
    expect(detail, contains('local_songs_match_key'));
  });
}
