/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_subsonic_service.dart';
import 'package:crossonic/data/repositories/linking/song_authority.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

const fixturePath = 'test/fixtures/local_library';

final secondAlbumId = localAlbumId('Second Album', 'Test Artist');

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

/// The server's view of the Alpha recording, with metadata the local file does
/// not carry (a later year, a different genre and a track number).
ChildModel serverAlpha() => ChildModel(
  id: 'srv-1',
  parent: null,
  isDir: false,
  title: 'Alpha',
  album: 'Second Album',
  artist: 'Test Artist',
  track: 9,
  year: 2022,
  genre: 'Synth',
  coverArt: null,
  size: null,
  contentType: null,
  suffix: null,
  transcodedContentType: null,
  transcodedSuffix: null,
  duration: 2,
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

T ok<T>(Result<T> result) {
  expect(result, isA<Ok<T>>(), reason: 'expected ok but got $result');
  return (result as Ok<T>).value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory music;
  late db.Database database;
  late SongRepository songs;
  late SongLinkRepository links;
  late LocalLibrarySource library;
  late LocalSubsonicService service;
  late SongAuthority authority;

  final con = Connection(
    baseUri: AuthRepository.localServerUri,
    auth: EmptyAuth(),
    supportsPost: false,
    serverId: AuthRepository.localServerId,
  );

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('song_authority_test');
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
    authority = SongAuthority(database: database, links: links, songs: songs);
    library = LocalLibrarySource(database: database, folder: music.path);
    service = LocalSubsonicService(database: database, library: library);
    await library.scan();
  });

  tearDown(() async {
    await database.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<List<Song>> localSongs() async {
    final album = ok(await service.getAlbum(con, secondAlbumId));
    final children = album.song ?? const <ChildModel>[];
    return (await songs.songsFromChildModels(
      children,
      serverId: AuthRepository.localServerId,
    )).toList();
  }

  Future<Song> serverAlphaSong() async {
    await songs.songFromChildModel(serverAlpha(), serverId: 'srvA');
    final row = await (database.select(
      database.songTable,
    )..where((t) => t.id.equals('srvA:srv-1'))).getSingle();
    return songs.songFromDBModel(row);
  }

  test('server metadata wins for server-known songs', () async {
    final server = await serverAlphaSong();
    final resolved = await authority.resolve([...await localSongs(), server]);

    final alphas = resolved.where((song) => song.title == 'Alpha').toList();
    expect(alphas, hasLength(1));
    final alpha = alphas.single;
    expect(alpha.id, 'srvA:srv-1');
    expect(alpha.releaseDate?.year, 2022);
    expect(alpha.genres, ['Synth']);
    expect(alpha.trackNr, 9);
  });

  test('local-only songs keep local metadata', () async {
    await serverAlphaSong();
    final local = await localSongs();
    final resolved = await authority.resolve(local);

    final beta = resolved.singleWhere((song) => song.title == 'Beta');
    expect(beta.id, startsWith('local:'));
    expect(beta.releaseDate?.year, 2021);
    expect(beta.genres, ['Electronic']);
  });

  test(
    'server entry not in display is substituted from the stored row',
    () async {
      await serverAlphaSong();
      final local = await localSongs();
      final alphaLocal = local.singleWhere((song) => song.title == 'Alpha');

      final resolved = await authority.resolve(local);

      final alphas = resolved.where((song) => song.title == 'Alpha').toList();
      expect(alphas, hasLength(1));
      expect(alphas.single.id, isNot(alphaLocal.id));
      expect(alphas.single.id, 'srvA:srv-1');
      expect(alphas.single.releaseDate?.year, 2022);

      final beta = resolved.singleWhere((song) => song.title == 'Beta');
      expect(beta.releaseDate?.year, 2021);
    },
  );

  test('no duplicate entries', () async {
    final server = await serverAlphaSong();
    final local = await localSongs();
    final resolved = await authority.resolve([...local, server]);

    final titles = resolved.map((song) => song.title).toList();
    expect(titles.toSet(), hasLength(titles.length));
    expect(titles.where((title) => title == 'Alpha'), hasLength(1));
    expect(titles.where((title) => title == 'Beta'), hasLength(1));
  });
}
