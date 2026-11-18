/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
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
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart'
    show KeyValueStore;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

class MockDatabase extends Mock implements db.Database {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockKeyValueStore extends Mock implements KeyValueStore {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

/// A client that answers 200 and breaks the response stream: the temp sink
/// cleanup in the downloader has to survive this path.
class _BrokenStreamClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        Stream.error(http.ClientException('stream broke')),
        200,
      );
}

Song makeSong(
  String id, {
  String? contentType,
  int? bitRate,
  String title = 'test',
  String displayArtist = '',
  int? size,
  String? suffix,
}) => Song(
  id: id,
  coverId: '',
  title: title,
  displayArtist: displayArtist,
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
  size: size,
  suffix: suffix,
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
  late MockKeyValueStore keyValue;
  late MockFavoritesRepository favorites;

  setUp(() {
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    keyValue = MockKeyValueStore();
    favorites = MockFavoritesRepository();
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
      keyValue: keyValue,
      favorites: favorites,
      // no database behind this downloader: the local format cache is stubbed
      // off, so these tests exercise the server path
      localFormat: (id) async => null,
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

  group('saving a song to a file on native', () {
    late Directory tempDir;
    late List<({String filename, String mimeType, Uint8List bytes})> saves;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      tempDir = Directory.systemTemp.createTempSync('crossonic-save-test');
      // the temp dir the app asks path_provider for is a real directory on
      // disk, so the streamed bytes and the cleanup are the real thing
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel("plugins.flutter.io/path_provider"),
            (call) => call.method == 'getTemporaryDirectory'
                ? Future.value(tempDir.path)
                : Future.value(null),
          );
      saves = [];
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    /// A downloader with a canned server response and a fake save dialog.
    /// The fake records every call and can inspect the temp directory while
    /// the save is running, which is the point the transfer has to survive.
    SongDownloader build({
      required int status,
      required List<int> body,
      required Future<Result<String>> Function(
        String filename,
        String mimeType,
        Uint8List bytes
      )
      save,
    }) {
      return SongDownloader(
        db: MockDatabase(),
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: keyValue,
        favorites: favorites,
        client: MockClient((request) async => http.Response.bytes(body, status)),
        saveBytes:
            ({
              required String filename,
              required String mimeType,
              required Uint8List bytes,
            }) async {
              saves.add((filename: filename, mimeType: mimeType, bytes: bytes));
              return save(filename, mimeType, bytes);
            },
      );
    }

    test(
      'a FLAC source is saved as the server-side mp3, named from artist and title',
      () async {
        final song = makeSong(
          'flac1',
          contentType: 'audio/flac',
          bitRate: 900,
          title: 'Song',
          displayArtist: 'Artist',
        );
        when(() => repo.getSong('flac1')).thenAnswer((_) async => Result.ok(song));
        final bytes = List<int>.generate(300, (i) => i % 256);
        final dl = build(
          status: 200,
          body: bytes,
          save: (filename, mimeType, b) async {
            // the streamed bytes must be on disk at the moment the dialog is
            // handed them
            expect(tempDir.listSync().length, 1);
            return const Result<String>.ok('/fake/Artist - Song.mp3');
          },
        );

        final result = await dl.downloadToFile(song);

        expect(result, isA<Ok<String>>());
        expect((result as Ok<String>).value, '/fake/Artist - Song.mp3');
        expect(saves.length, 1);
        expect(saves.first.filename, 'Artist - Song.mp3');
        expect(saves.first.mimeType, 'audio/mpeg');
        expect(saves.first.bytes, bytes);
        expect(tempDir.listSync().toList(), isEmpty, reason: 'temp file cleaned up');
      },
    );

    test('a lossy source is saved as the server-side mp3 transcode', () async {
      final song = makeSong(
        'opus1',
        contentType: 'audio/opus',
        bitRate: 128,
        title: 'Song',
        displayArtist: 'Artist',
      );
      when(() => repo.getSong('opus1')).thenAnswer((_) async => Result.ok(song));
      final dl = build(
        status: 200,
        body: [1, 2, 3],
        save: (filename, mimeType, b) async =>
            const Result<String>.ok('/fake/x.mp3'),
      );

      final uri = await downloader.downloadUriFor('opus1');
      expect(uri!.path, '/rest/stream');
      expect(uri.queryParameters['format'], 'mp3');
      expect(uri.queryParameters['maxBitRate'], '320');

      final result = await dl.downloadToFile(song);

      expect(result, isA<Ok<String>>());
      expect(saves.first.filename, 'Artist - Song.mp3');
      expect(saves.first.mimeType, 'audio/mpeg');
      expect(tempDir.listSync().toList(), isEmpty);
    });

    // Regression guard for the existing single-file download: the sync
    // quality governs the offline library only. With 'best' selected, a
    // single save must still request the format its own choice names — the
    // default choice of a FLAC source is the mp3 transcode, not the original.
    test('the sync quality does not change what a single save requests', () async {
      final song = makeSong(
        'flac1',
        contentType: 'audio/flac',
        bitRate: 900,
        title: 'Song',
        displayArtist: 'Artist',
        suffix: 'flac',
      );
      when(() => repo.getSong('flac1')).thenAnswer((_) async => Result.ok(song));
      final requests = <Uri>[];
      final dl = SongDownloader(
        db: MockDatabase(),
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: keyValue,
        favorites: favorites,
        localFormat: (id) async => null,
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response.bytes([1, 2, 3], 200);
        }),
        saveBytes:
            ({
              required String filename,
              required String mimeType,
              required Uint8List bytes,
            }) async => const Result<String>.ok('/fake/Artist - Song.mp3'),
      );
      when(() => keyValue.store<String>(any(), any())).thenAnswer((_) async {});
      await dl.setSyncQuality(SyncQuality.best);

      final result = await dl.downloadToFile(song);

      expect(result, isA<Ok<String>>());
      expect(requests, hasLength(1));
      expect(requests.single.path, '/rest/stream');
      expect(requests.single.queryParameters['format'], 'mp3');
      expect(requests.single.queryParameters['maxBitRate'], '320');
    });

    test('a cancelled dialog reports the cancel and leaves no temp file', () async {
      final song = makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192);
      when(() => repo.getSong('mp31')).thenAnswer((_) async => Result.ok(song));
      final dl = build(
        status: 200,
        body: [1, 2, 3],
        save: (filename, mimeType, b) async =>
            const Result<String>.error(CanceledException()),
      );

      final result = await dl.downloadToFile(song);

      expect(result, isA<Err>());
      expect((result as Err).error, isA<CanceledException>());
      expect(saves.length, 1, reason: 'the dialog was reached');
      expect(tempDir.listSync().toList(), isEmpty);
    });

    test('a server error is reported and nothing is handed to the dialog', () async {
      final song = makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192);
      when(() => repo.getSong('mp31')).thenAnswer((_) async => Result.ok(song));
      final dl = build(
        status: 500,
        body: 'internal error'.codeUnits,
        save: (filename, mimeType, b) async => const Result<String>.ok('/x'),
      );

      final result = await dl.downloadToFile(song);

      expect(result, isA<Err>());
      expect((result as Err).error, isA<ServerException>());
      expect(saves, isEmpty);
      expect(tempDir.listSync().toList(), isEmpty);
    });

    test('a stream error closes the temp sink and leaves no temp file', () async {
      final song = makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192);
      when(() => repo.getSong('mp31')).thenAnswer((_) async => Result.ok(song));
      // MockClient only returns whole responses; this client answers 200 and
      // breaks the response stream, the path the sink cleanup has to survive
      final dl = SongDownloader(
        db: MockDatabase(),
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: keyValue,
        favorites: favorites,
        client: _BrokenStreamClient(),
        saveBytes:
            ({
              required String filename,
              required String mimeType,
              required Uint8List bytes,
            }) async => const Result<String>.ok(''),
      );

      final result = await dl.downloadToFile(song);

      expect(result, isA<Err>());
      expect(saves, isEmpty);
      // the sink was opened and must have been closed and cleaned by the finally
      expect(tempDir.listSync().toList(), isEmpty);
    });

    test('saving to a file touches neither the database nor the offline library', () async {
      // MockDatabase is unstubbed: any access to its managers throws, so
      // reaching here means the save wrote no row; the downloader is never
      // init()ed, so it has no downloaded_songs directory to touch
      final song = makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192);
      when(() => repo.getSong('mp31')).thenAnswer((_) async => Result.ok(song));
      final dl = build(
        status: 200,
        body: [1, 2, 3],
        save: (filename, mimeType, b) async => const Result<String>.ok('/fake/saved.mp3'),
      );

      expect(await dl.downloadToFile(song), isA<Ok<String>>());
    });
  });

  group('saving a song in a chosen format', () {
    late Directory tempDir;
    late List<({String filename, String mimeType, Uint8List bytes})> saves;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      tempDir = Directory.systemTemp.createTempSync('crossonic-choice-test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel("plugins.flutter.io/path_provider"),
            (call) => call.method == 'getTemporaryDirectory'
                ? Future.value(tempDir.path)
                : Future.value(null),
          );
      saves = [];
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    SongDownloader build(http.Client client) {
      return SongDownloader(
        db: MockDatabase(),
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: keyValue,
        favorites: favorites,
        client: client,
        saveBytes:
            ({
              required String filename,
              required String mimeType,
              required Uint8List bytes,
            }) async {
              saves.add((filename: filename, mimeType: mimeType, bytes: bytes));
              return Result.ok(filename);
            },
      );
    }

    Song flacSong() => makeSong(
      'flac1',
      contentType: 'audio/flac',
      bitRate: 900,
      title: 'Song',
      displayArtist: 'Artist',
      size: 300,
      suffix: 'flac',
    );

    Song mp3Song() => makeSong(
      'mp31',
      contentType: 'audio/mpeg',
      bitRate: 192,
      title: 'Song',
      displayArtist: 'Artist',
    );

    test('the FLAC choice fetches the original file as .flac', () async {
      final song = flacSong();
      final bytes = List<int>.generate(300, (i) => i % 256);
      final requests = <http.Request>[];
      final dl = build(
        MockClient((request) async {
          requests.add(request);
          return http.Response.bytes(bytes, 200);
        }),
      );

      final result = await dl.saveWithChoice(
        song,
        downloadChoices(song).first,
        cancellation: DownloadCancellation(),
      );

      expect(result, isA<Ok<String>>());
      expect(requests.single.url.path, '/rest/download');
      expect(requests.single.url.queryParameters['format'], isNull);
      expect(requests.single.url.queryParameters['maxBitRate'], isNull);
      expect(saves.single.filename, endsWith('.flac'));
      expect(saves.single.bytes, bytes);
    });

    test('the MP3 choice requests the server-side transcode as .mp3', () async {
      final song = flacSong();
      final requests = <http.Request>[];
      final dl = build(
        MockClient((request) async {
          requests.add(request);
          return http.Response.bytes([7, 8, 9], 200);
        }),
      );

      final result = await dl.saveWithChoice(
        song,
        downloadChoices(song).last,
        cancellation: DownloadCancellation(),
      );

      expect(result, isA<Ok<String>>());
      expect(requests.single.url.path, '/rest/stream');
      expect(requests.single.url.queryParameters['format'], 'mp3');
      expect(requests.single.url.queryParameters['maxBitRate'], '320');
      expect(saves.single.filename, endsWith('.mp3'));
    });

    test(
      'an mp3 source keeps its original bytes and never transcodes',
      () async {
        final song = mp3Song();
        final choices = downloadChoices(song);
        expect(choices, hasLength(1));
        final paths = <String>[];
        final dl = build(
          MockClient((request) async {
            paths.add(request.url.path);
            return http.Response.bytes([1, 2, 3], 200);
          }),
        );

        final result = await dl.saveWithChoice(
          song,
          choices.single,
          cancellation: DownloadCancellation(),
        );

        expect(result, isA<Ok<String>>());
        expect(paths, ['/rest/download']);
        expect(saves.single.filename, endsWith('.mp3'));
      },
    );

    test(
      'progress reports the announced total from zero to complete',
      () async {
        final song = mp3Song();
        final progress = <(int, int?)>[];
        final dl = build(
          MockClient.streaming(
            (request, bodyStream) async => http.StreamedResponse(
              Stream.fromIterable([
                [1, 2, 3],
                [4, 5, 6],
                [7, 8, 9],
              ]),
              200,
              contentLength: 9,
            ),
          ),
        );

        final result = await dl.saveWithChoice(
          song,
          downloadChoices(song).single,
          onProgress: (received, total) => progress.add((received, total)),
          cancellation: DownloadCancellation(),
        );

        expect(result, isA<Ok<String>>());
        expect(progress.first, (0, 9));
        expect(progress.last, (9, 9));
        final received = progress.map((p) => p.$1).toList();
        for (var i = 1; i < received.length; i++) {
          expect(received[i], greaterThan(received[i - 1]));
        }
      },
    );

    test(
      'a cancel mid-stream yields CanceledException and saves nothing',
      () async {
        final song = mp3Song();
        final controller = StreamController<List<int>>();
        final cancellation = DownloadCancellation();
        var canceled = false;
        final dl = build(
          MockClient.streaming(
            (request, bodyStream) async =>
                http.StreamedResponse(controller.stream, 200, contentLength: 6),
          ),
        );

        final future = dl.saveWithChoice(
          song,
          downloadChoices(song).single,
          onProgress: (received, total) {
            if (!canceled) {
              canceled = true;
              scheduleMicrotask(cancellation.cancel);
            }
          },
          cancellation: cancellation,
        );
        controller.add([1, 2, 3]);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        controller.add([4, 5, 6]);
        await controller.close();

        final result = await future;
        expect(result, isA<Err>());
        expect((result as Err).error, isA<CanceledException>());
        expect(saves, isEmpty);
        expect(tempDir.listSync().toList(), isEmpty);
      },
    );

    test('a server error is reported without saving anything', () async {
      final song = mp3Song();
      final dl = build(
        MockClient((request) async => http.Response('internal error', 500)),
      );

      final result = await dl.saveWithChoice(
        song,
        downloadChoices(song).single,
        cancellation: DownloadCancellation(),
      );

      expect(result, isA<Err>());
      expect((result as Err).error, isA<ServerException>());
      expect(saves, isEmpty);
      expect(tempDir.listSync().toList(), isEmpty);
    });
  });

  group('enqueuing an offline download', () {
    late db.Database memoryDb;

    setUp(() async {
      memoryDb = db.Database(NativeDatabase.memory());
    });

    tearDown(() async {
      await memoryDb.close();
    });

    SongDownloader makeDownloader(bool enqueueResult) => SongDownloader(
      db: memoryDb,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: repo,
      keyValue: keyValue,
      favorites: favorites,
      enqueue: (task) async => enqueueResult,
    );

    test('a failed enqueue deletes the row it inserted', () async {
      when(() => repo.getSong('mp31')).thenAnswer(
        (_) async =>
            Result.ok(makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192)),
      );
      final result = await makeDownloader(false).toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );
      expect(result, isA<Err>());
      // A row with no download task would make _update() re-enqueue forever.
      expect(await memoryDb.managers.songDownloadTable.get(), isEmpty);
    });

    test('a successful enqueue keeps the row', () async {
      when(() => repo.getSong('mp31')).thenAnswer(
        (_) async =>
            Result.ok(makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192)),
      );
      final result = await makeDownloader(true).toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );
      expect(result, isA<Ok>());
      expect(await memoryDb.managers.songDownloadTable.get(), hasLength(1));
    });
  });

  group('the sync quality setting', () {
    late db.Database keyValueDb;
    late KeyValueRepository keyValue;
    late SongDownloader downloader;

    setUp(() async {
      keyValueDb = db.Database(NativeDatabase.memory());
      keyValue = KeyValueRepository(database: keyValueDb);
      // a real key-value store: setSyncQuality writes through to it, so the
      // persistence is the real thing, not a mock
      downloader = SongDownloader(
        db: MockDatabase(),
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: keyValue,
        favorites: favorites,
        // no database: the local format cache is stubbed off
        localFormat: (id) async => null,
      );
    });

    tearDown(() async {
      await keyValueDb.close();
    });

    test('the default is compressed, the format the sync flow always stored', () {
      expect(downloader.syncQuality, SyncQuality.compressed);
    });

    test('best quality fetches the original file for every source', () async {
      await downloader.setSyncQuality(SyncQuality.best);
      for (final (id, type, rate) in [
        ('flac1', 'audio/flac', 900),
        ('mp31', 'audio/mpeg', 192),
        ('opus1', 'audio/opus', 128),
      ]) {
        when(
          () => repo.getSong(id),
        ).thenAnswer((_) async => Result.ok(makeSong(id, contentType: type, bitRate: rate)));
        final uri = await downloader.downloadUriFor(id);
        expect(uri!.path, '/rest/download', reason: id);
        expect(uri.queryParameters['format'], isNull, reason: id);
        expect(uri.queryParameters['maxBitRate'], isNull, reason: id);
        // 'best' is the same request for every source, so the URL is built
        // without reading the metadata at all
        verifyNever(() => repo.getSong(id));
      }
    });

    test('compressed quality keeps the existing format rule', () async {
      await downloader.setSyncQuality(SyncQuality.compressed);

      when(
        () => repo.getSong('flac1'),
      ).thenAnswer(
        (_) async => Result.ok(makeSong('flac1', contentType: 'audio/flac', bitRate: 900)),
      );
      final flac = await downloader.downloadUriFor('flac1');
      expect(flac!.path, '/rest/stream');
      expect(flac.queryParameters['format'], 'mp3');
      expect(flac.queryParameters['maxBitRate'], '320');

      when(
        () => repo.getSong('mp31'),
      ).thenAnswer(
        (_) async => Result.ok(makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192)),
      );
      final mp3 = await downloader.downloadUriFor('mp31');
      expect(mp3!.path, '/rest/download');
      expect(mp3.queryParameters['format'], isNull);
    });

    test('setting the quality persists it and updates the in-memory value', () async {
      await downloader.setSyncQuality(SyncQuality.best);
      expect(downloader.syncQuality, SyncQuality.best);
      expect(
        await keyValue.loadString(SongDownloader.syncQualityKey),
        'best',
      );
    });

    // The stored value is what the next start (init) resolves. The name is the
    // persisted contract: renaming an enum value silently resets every client
    // to the default, and coming back as the wrong policy re-downloads the
    // whole offline library.
    test('the stored value round-trips to the quality it names', () async {
      await downloader.setSyncQuality(SyncQuality.best);
      expect(
        SongDownloader.syncQualityFromStored(
          await keyValue.loadString(SongDownloader.syncQualityKey),
        ),
        SyncQuality.best,
      );

      await downloader.setSyncQuality(SyncQuality.compressed);
      expect(
        SongDownloader.syncQualityFromStored(
          await keyValue.loadString(SongDownloader.syncQualityKey),
        ),
        SyncQuality.compressed,
      );
      // the enum names are the stored strings, not a second spelling
      expect(SyncQuality.values.map((q) => q.name), ['best', 'compressed']);
    });

    test('an absent setting falls back to the compressed default', () {
      expect(SongDownloader.syncQualityFromStored(null), SyncQuality.compressed);
      expect(SyncQuality.compressed, SongDownloader.defaultSyncQuality);
    });

    test('a setting this build does not know falls back to the default', () {
      // a newer version may have stored a policy this build has no rule for;
      // startup must not throw and the library must not be re-fetched into a
      // format nobody picked
      expect(
        SongDownloader.syncQualityFromStored('lossless'),
        SongDownloader.defaultSyncQuality,
      );
      expect(
        SongDownloader.syncQualityFromStored(''),
        SongDownloader.defaultSyncQuality,
      );
    });

    test('a repeated pick writes nothing and notifies nothing', () async {
      final store = MockKeyValueStore();
      final dl = SongDownloader(
        db: MockDatabase(),
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: store,
        favorites: favorites,
        localFormat: (id) async => null,
      );
      var changes = 0;
      dl.addListener(() => changes++);

      // the default is compressed: picking it again must not re-run the sync
      final result = await dl.setSyncQuality(SyncQuality.compressed);

      expect(result, isA<Ok>());
      expect(changes, 0);
      verifyNever(() => store.store<String>(any(), any()));
    });

    test('a failed setting write is reported and keeps the current policy', () async {
      final store = MockKeyValueStore();
      when(() => store.store<String>(any(), any())).thenAnswer(
        (_) async => throw Exception('disk full'),
      );
      final dl = SongDownloader(
        db: MockDatabase(),
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: repo,
        keyValue: store,
        favorites: favorites,
        localFormat: (id) async => null,
      );

      final result = await dl.setSyncQuality(SyncQuality.best);

      expect(result, isA<Err>());
      // nothing was stored, so the in-memory policy must not claim it was,
      // or the next sync re-fetches into a policy the next start forgets
      expect(dl.syncQuality, SongDownloader.defaultSyncQuality);
    });

    test('saving a single file is unaffected by the sync quality setting', () async {
      // the explicit chooser path is the single-file download and keeps its
      // own format; the sync setting must not change it
      await downloader.setSyncQuality(SyncQuality.best);
      final song = makeSong(
        'flac1',
        contentType: 'audio/flac',
        bitRate: 900,
        suffix: 'flac',
      );
      when(() => repo.getSong('flac1')).thenAnswer((_) async => Result.ok(song));
      // the FLAC choice still requests the original, the mp3 choice the
      // transcode: downloadUriFor honours an explicit choice, not the setting
      final flacUri = await downloader.downloadUriFor(
        'flac1',
        choice: downloadChoices(song).first,
      );
      expect(flacUri!.path, '/rest/download');
      final mp3Uri = await downloader.downloadUriFor(
        'flac1',
        choice: downloadChoices(song).last,
      );
      expect(mp3Uri!.path, '/rest/stream');
      expect(mp3Uri.queryParameters['format'], 'mp3');
    });
  });

  group('the sync format from the local cache', () {
    // the playlist and favorites sync store contentType and bitRate for every
    // song the app has seen; the sync must decide the format from that cache
    // and ask the server only for a song it has never seen
    late db.Database localDb;
    late KeyValueRepository localKeyValue;

    setUp(() async {
      localDb = db.Database(NativeDatabase.memory());
      localKeyValue = KeyValueRepository(database: localDb);
    });

    tearDown(() async {
      await localDb.close();
    });

    Future<void> cacheSong(
      String id, {
      String? contentType,
      int? bitRate,
    }) => localDb.managers.songTable.create(
      (o) => o(
        id: id,
        coverId: '',
        title: id,
        displayArtist: '',
        updated: DateTime.now(),
        contentType: Value(contentType),
        bitRate: Value(bitRate),
      ),
    );

    SongDownloader cached({
      Future<bool> Function(DownloadTask)? enqueue,
    }) => SongDownloader(
      db: localDb,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: repo,
      keyValue: localKeyValue,
      favorites: favorites,
      enqueue: enqueue,
    );

    test(
      'a cached flac row is served as the transcode, with no metadata call',
      () async {
        await cacheSong('flac1', contentType: 'audio/flac', bitRate: 900);
        final uri = await cached().downloadUriFor('flac1');
        expect(uri!.path, '/rest/stream');
        expect(uri.queryParameters['id'], 'flac1');
        expect(uri.queryParameters['format'], 'mp3');
        expect(uri.queryParameters['maxBitRate'], '320');
        // the format came from the cache: the server was never asked
        verifyNever(() => repo.getSong('flac1'));
      },
    );

    test(
      'a cached mp3 row is served as its own bytes, with no metadata call',
      () async {
        await cacheSong('mp31', contentType: 'audio/mpeg', bitRate: 192);
        final uri = await cached().downloadUriFor('mp31');
        expect(uri!.path, '/rest/download');
        expect(uri.queryParameters['format'], isNull);
        verifyNever(() => repo.getSong('mp31'));
      },
    );

    test('a song the app has not cached falls back to the server', () async {
      when(
        () => repo.getSong('new1'),
      ).thenAnswer(
        (_) async => Result.ok(makeSong('new1', contentType: 'audio/opus', bitRate: 128)),
      );
      final uri = await cached().downloadUriFor('new1');
      expect(uri!.path, '/rest/stream');
      expect(uri.queryParameters['format'], 'mp3');
      verify(() => repo.getSong('new1')).called(1);
    });

    test('a cached row without a content type is not trusted', () async {
      await cacheSong('op1');
      when(
        () => repo.getSong('op1'),
      ).thenAnswer(
        (_) async => Result.ok(makeSong('op1', contentType: 'audio/opus', bitRate: 128)),
      );
      final uri = await cached().downloadUriFor('op1');
      expect(uri!.path, '/rest/stream');
      verify(() => repo.getSong('op1')).called(1);
    });

    test('the queue enqueues the transcode for a cached flac song', () async {
      await cacheSong('flac1', contentType: 'audio/flac', bitRate: 900);
      final urls = <String>[];
      final dl = cached(
        enqueue: (task) async {
          urls.add(task.url);
          return true;
        },
      );

      final result = await dl.toggleDownload(
        makeSong('flac1', contentType: 'audio/flac', bitRate: 900),
      );

      expect(result, isA<Ok>());
      final url = Uri.parse(urls.single);
      expect(url.path, '/rest/stream');
      expect(url.queryParameters['format'], 'mp3');
      expect(url.queryParameters['maxBitRate'], '320');
      // the queue got the transcode URL from the cache, in one request
      expect(urls, hasLength(1));
      verifyNever(() => repo.getSong('flac1'));
    });

    test('the queue enqueues the original file in best quality', () async {
      await cacheSong('flac1', contentType: 'audio/flac', bitRate: 900);
      final urls = <String>[];
      final dl = cached(
        enqueue: (task) async {
          urls.add(task.url);
          return true;
        },
      );
      await dl.setSyncQuality(SyncQuality.best);

      final result = await dl.toggleDownload(
        makeSong('flac1', contentType: 'audio/flac', bitRate: 900),
      );

      expect(result, isA<Ok>());
      final url = Uri.parse(urls.single);
      // 'best' keeps the server's original file even for a cached flac row
      expect(url.path, '/rest/download');
      expect(url.queryParameters['format'], isNull);
      expect(url.queryParameters['maxBitRate'], isNull);
      verifyNever(() => repo.getSong('flac1'));
    });

    test(
      'an explicit chooser format is served by the chooser path, not the cache',
      () async {
        // the single-file download keeps its own format: a cached row must not
        // change what the FLAC choice asks for
        await cacheSong('flac1', contentType: 'audio/flac', bitRate: 900);
        final song = makeSong(
          'flac1',
          contentType: 'audio/flac',
          bitRate: 900,
          suffix: 'flac',
        );
        final dl = cached();

        final flac = await dl.downloadUriFor(
          'flac1',
          choice: downloadChoices(song).first,
        );
        expect(flac!.path, '/rest/download');
        final mp3 = await dl.downloadUriFor(
          'flac1',
          choice: downloadChoices(song).last,
        );
        expect(mp3!.path, '/rest/stream');
        expect(mp3.queryParameters['format'], 'mp3');
      },
    );

    test(
      'best quality takes the original bytes without reading any metadata',
      () async {
        await cacheSong('flac1', contentType: 'audio/flac', bitRate: 900);
        final dl = cached();
        await dl.setSyncQuality(SyncQuality.best);

        final uri = await dl.downloadUriFor('flac1');
        expect(uri!.path, '/rest/download');
        verifyNever(() => repo.getSong('flac1'));
      },
    );
  });
}
