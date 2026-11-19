/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

@TestOn('browser')
library;

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart'
    show KeyValueStore;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockDatabase extends Mock implements db.Database {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockKeyValueStore extends Mock implements KeyValueStore {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

Song makeSong(String id, {String contentType = 'audio/flac', int? bitRate}) =>
    Song(
      id: id,
      coverId: '',
      title: id,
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
      size: null,
      suffix: null,
    );

/// The browser has no offline library, so every local sync surface gates on
/// [SongDownloader.localSyncSupported] and renders nothing. The state API
/// must report the platform's absence as one consistent no-state, not a
/// half-state a page would draw.
void main() {
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockKeyValueStore store;

  setUpAll(() {
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(<String, Iterable<String>>{});
  });

  setUp(() {
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    store = MockKeyValueStore();
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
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
  });

  SongDownloader makeDownloader() => SongDownloader(
    db: MockDatabase(),
    auth: auth,
    subsonic: subsonic,
    subsonicRepo: MockSubsonicRepository(),
    keyValue: store,
    favorites: MockFavoritesRepository(),
  );

  test('the browser reports no local sync support', () {
    expect(makeDownloader().localSyncSupported, isFalse);
  });

  test('the browser accepts the setting as a no-op and reports empty progress', () async {
    final downloader = makeDownloader();

    final setting = await downloader.setFavoritesDownload(true);

    expect(setting, isA<Ok>());
    expect(downloader.downloadFavorites, isFalse);
    final progress = await downloader.syncProgress();
    expect(progress.total, 0);
    expect(progress.downloaded, 0);
    expect(progress.queued, 0);
    expect(progress.active, isFalse);
  });

  // The thin client has no offline library, so the quality setting has no
  // policy to apply: it must not be stored (a stored value would apply the
  // moment the same account runs on a phone) and the client keeps asking for
  // the compressed server-side transcode, which is all its single-file saves
  // ever request.
  test('the browser keeps the compressed policy whatever the page asks for',
      () async {
    final downloader = makeDownloader();

    final result = await downloader.setSyncQuality(SyncQuality.best);

    expect(result, isA<Ok>());
    expect(downloader.syncQuality, SyncQuality.compressed);
    verifyNever(() => store.store(any(), any()));
  });

  test('the browser asks the server for the compressed transcode', () async {
    final song = makeSong('flac1', bitRate: 900);
    final downloader = makeDownloader();
    final mp3Choice = downloadChoices(
      song,
    ).firstWhere((choice) => choice.format == DownloadFormat.mp3);

    final uri = await downloader.downloadUriFor(
      song.id,
      choice: mp3Choice,
    );

    expect(uri!.path, '/rest/stream');
    expect(uri.queryParameters['id'], 'flac1');
    expect(uri.queryParameters['format'], 'mp3');
    expect(uri.queryParameters['maxBitRate'], '320');
    // the original bytes stay available as their own choice
    final original = await downloader.downloadUriFor(
      song.id,
      choice: downloadChoices(
        song,
      ).firstWhere((choice) => choice.format == DownloadFormat.flac),
    );
    expect(original!.path, '/rest/download');
    expect(original.queryParameters['format'], isNull);
  });

  test('a collection request is a no-op in the browser', () async {
    final downloader = makeDownloader();

    final result = await downloader.setCollectionSync(
      SyncCollectionType.album,
      'alb1',
    );

    expect(result, isA<Ok>());
    expect(
      downloader.isCollectionSynced(SyncCollectionType.album, 'alb1'),
      isFalse,
      reason: 'the browser has no offline library to keep a collection in',
    );
  });
}
