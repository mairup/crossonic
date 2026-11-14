/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockDatabase extends Mock implements db.Database {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

Song makeSong(String id, {String? contentType, int? bitRate}) => Song(
  id: id,
  coverId: '',
  title: 'test',
  displayArtist: '',
  artists: [],
  album: null,
  genres: [],
  duration: null,
  bpm: null,
  trackNr: null,
  discNr: null,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: contentType,
  sampleRate: null,
  bitDepth: null,
  bitRate: bitRate,
);

void main() {
  setUpAll(() {
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(<String, Iterable<String>>{});
  });

  late SongDownloader downloader;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockSubsonicRepository repo;

  setUp(() {
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse('http://music.example:4533'),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    // generateQuery passes the requested parameters through unchanged
    when(
      () => subsonic.generateQuery(
        any(),
        any(),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenAnswer(
      (i) => i.positionalArguments[0] as Map<String, Iterable<String>>,
    );
    downloader = SongDownloader(
      db: MockDatabase(),
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: repo,
    );
  });

  test('flac download requests a server-side mp3 320 transcode', () async {
    when(() => repo.getSong('flac1')).thenAnswer(
      (_) async =>
          Result.ok(makeSong('flac1', contentType: 'audio/flac', bitRate: 900)),
    );
    final uri = await downloader.downloadUriFor('flac1');
    expect(uri!.path, '/rest/stream');
    expect(uri.queryParameters['id'], 'flac1');
    expect(uri.queryParameters['format'], 'mp3');
    expect(uri.queryParameters['maxBitRate'], '320');
  });

  test('mp3 download fetches the original file, no transcode params', () async {
    when(() => repo.getSong('mp31')).thenAnswer(
      (_) async =>
          Result.ok(makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192)),
    );
    final uri = await downloader.downloadUriFor('mp31');
    expect(uri!.path, '/rest/download');
    expect(uri.queryParameters['format'], isNull);
    expect(uri.queryParameters['maxBitRate'], isNull);
    expect(uri.queryParameters['id'], 'mp31');
  });

  test('a song whose metadata can not be resolved yields no url', () async {
    when(() => repo.getSong('gone'))
        .thenAnswer((_) async => const Result.error(AppException("not found")));
    expect(await downloader.downloadUriFor('gone'), isNull);
  });

  test('saving a song with unresolvable metadata fails', () async {
    when(() => repo.getSong('gone'))
        .thenAnswer((_) async => const Result.error(AppException("not found")));
    expect(await downloader.saveToDisk(makeSong('gone')), isA<Err>());
  });

  test(
    'saving a file is unsupported on a platform with no save handler',
    () async {
      when(() => repo.getSong('mp31')).thenAnswer(
        (_) async => Result.ok(
          makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
        ),
      );
      expect(await downloader.saveToDisk(makeSong('mp31')), isA<Err>());
    },
  );
}
