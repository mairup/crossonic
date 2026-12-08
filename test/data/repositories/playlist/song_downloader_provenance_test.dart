/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/converters/date_converter.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

/// The layout path the sync would write the seeded song to:
/// `Artist/Album (2020)/01 - Track.mp3`.
const layoutPath = 'Artist/Album (2020)/01 - Track.mp3';

void main() {
  // The matcher the re-sync runs before it enqueues: a song the sync folder
  // already holds — through the link table, the match key, or the folder's
  // provenance — is marked downloaded instead of downloaded from scratch.
  // These tests drive [SongDownloader.matchCachedSongs] directly, the seam
  // `_update()` calls between reconciliation and the enqueue pass.

  late Directory temp;
  late db.Database database;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockSubsonicRepository repo;
  late KeyValueRepository keyValue;
  late MockFavoritesRepository favorites;
  late int enqueued;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    registerFallbackValue(<String, Iterable<String>>{});
  });

  setUp(() {
    temp = Directory.systemTemp.createTempSync('downloader_prov_test');
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    favorites = MockFavoritesRepository();
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    enqueued = 0;
  });

  tearDown(() async {
    await database.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<SongDownloader> makeReadyDownloader() async {
    final downloader = SongDownloader(
      db: database,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: repo,
      keyValue: keyValue,
      favorites: favorites,
      enqueue: (task) async {
        enqueued++;
        return true;
      },
      defaultDir: () async => temp.path,
      taskLocation: () async => (
        base: BaseDirectory.applicationSupport,
        directory: 'downloaded_songs',
      ),
    );
    await downloader.resolveSyncFolder();
    return downloader;
  }

  /// A server song cached in `song`, the way a sync stores it.
  Future<void> seedSong({
    required String id,
    String title = 'Track',
    String artist = 'Artist',
    String? albumName = 'Album',
    int? year = 2020,
    int? durationMs = 200000,
    int? trackNr = 1,
    String? contentType,
  }) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: '',
      title: title,
      displayArtist: artist,
      albumId: Value(albumName != null ? 'alb1' : null),
      albumName: Value(albumName),
      durationMs: Value(durationMs),
      trackNr: Value(trackNr),
      discNr: const Value(1),
      releaseDate: Value(year != null ? Date(year: year, month: 1, day: 1) : null),
      contentType: Value(contentType),
      updated: DateTime.now(),
    ),
  );

  /// An indexed `local_songs` row for a file in the sync folder.
  Future<void> addLocalRow({
    required String uuid,
    String path = layoutPath,
    int? fileSize,
    int? durationMs = 200000,
    String? matchKey,
    String? serverSongId,
    String state = 'indexed',
  }) => database.managers.localSongsTable.create(
    (o) => o(
      uuid: uuid,
      path: path,
      state: Value(state),
      fileSize: Value(fileSize),
      durationMs: Value(durationMs),
      matchKey: Value(matchKey),
      serverSongId: Value(serverSongId),
      lastModified: DateTime.now(),
      scannedAt: DateTime.now(),
    ),
  );

  /// The file the sync folder holds, [bytes] long.
  Future<File> writeLayoutFile({
    String relativePath = layoutPath,
    int bytes = 1234,
  }) async {
    final file = File(
      p.join(temp.path, p.joinAll(relativePath.split('/'))),
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(bytes, 7));
    return file;
  }

  Future<db.LocalSongsTableData?> rowByUuid(String uuid) =>
      (database.select(
        database.localSongsTable,
      )..where((t) => t.uuid.equals(uuid))).getSingleOrNull();

  Future<int> matchedSongs() async {
    final rows = await database.select(database.folderProvenanceTable).get();
    var total = 0;
    for (final row in rows) {
      total += row.matchedSongs;
    }
    return total;
  }

  group('matchCachedSongs', () {
    test('a linked row with the file on disk is matched, not downloaded', () async {
      await seedSong(id: 'srvA:raw1');
      final file = await writeLayoutFile();
      await addLocalRow(uuid: 'u1', fileSize: 1234);
      await SongLinkRepository(database: database).linkExact(
        localUuid: 'u1',
        serverConfigId: 'srvA',
        serverSongId: 'raw1',
      );
      await FolderProvenanceRepository(
        database: database,
      ).record(temp.path, 'srvA');

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      final matched = await downloader.matchCachedSongs(songIds, {});

      expect(matched, 1);
      expect(songIds, isEmpty);
      expect(enqueued, 0);
      expect(downloader.isDownloaded('srvA:raw1'), isTrue);
      expect(downloader.getPath('srvA:raw1'), file.path);
      // the row converges to the state a fresh download left it in
      expect((await rowByUuid('u1'))!.serverSongId, 'srvA:raw1');
      expect(
        await SongLinkRepository(
          database: database,
        ).localUuidForServerSong('srvA', 'raw1'),
        'u1',
      );
      expect(await matchedSongs(), 1);
    });

    test('a linked song whose file is gone stays in the download set', () async {
      await seedSong(id: 'srvA:raw1');
      await addLocalRow(uuid: 'u1', fileSize: 1234);
      await SongLinkRepository(database: database).linkExact(
        localUuid: 'u1',
        serverConfigId: 'srvA',
        serverSongId: 'raw1',
      );

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      final matched = await downloader.matchCachedSongs(songIds, {});

      expect(matched, 0);
      expect(songIds, {'srvA:raw1'});
      expect(downloader.isDownloaded('srvA:raw1'), isFalse);
      expect((await rowByUuid('u1'))!.serverSongId, isNull);
    });

    test('a row whose indexed size differs from the file is not matched', () async {
      await seedSong(id: 'srvA:raw1');
      await writeLayoutFile(bytes: 999);
      await addLocalRow(uuid: 'u1', fileSize: 1234);
      await SongLinkRepository(database: database).linkExact(
        localUuid: 'u1',
        serverConfigId: 'srvA',
        serverSongId: 'raw1',
      );

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 0);
      expect(songIds, {'srvA:raw1'});
    });

    test('a row without an indexed size does not refuse the file', () async {
      await seedSong(id: 'srvA:raw1');
      final file = await writeLayoutFile(bytes: 999);
      await addLocalRow(uuid: 'u1', fileSize: null);
      await SongLinkRepository(database: database).linkExact(
        localUuid: 'u1',
        serverConfigId: 'srvA',
        serverSongId: 'raw1',
      );

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 1);
      expect(downloader.getPath('srvA:raw1'), file.path);
    });

    test('the match key matches a cached row without a link', () async {
      await seedSong(id: 'srvA:raw1');
      final file = await writeLayoutFile();
      await addLocalRow(
        uuid: 'u1',
        fileSize: 1234,
        matchKey: computeMatchKey(
          artist: 'Artist',
          album: 'Album',
          title: 'Track',
          durationMs: 200000,
        ),
      );

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 1);
      expect(songIds, isEmpty);
      expect(downloader.isDownloaded('srvA:raw1'), isTrue);
      expect(downloader.getPath('srvA:raw1'), file.path);
      // the match becomes an exact link, like a download would leave it
      expect(
        await SongLinkRepository(
          database: database,
        ).localUuidForServerSong('srvA', 'raw1'),
        'u1',
      );
      expect((await rowByUuid('u1'))!.serverSongId, 'srvA:raw1');
    });

    test('a different match key is not matched', () async {
      await seedSong(id: 'srvA:raw1');
      await writeLayoutFile();
      await addLocalRow(
        uuid: 'u1',
        fileSize: 1234,
        matchKey: computeMatchKey(
          artist: 'Artist',
          album: 'Album',
          title: 'Other Track',
          durationMs: 200000,
        ),
      );

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 0);
      expect(songIds, {'srvA:raw1'});
    });

    test('a row the sync already owns is reconcileLayout\'s, not the matcher\'s', () async {
      await seedSong(id: 'srvA:raw1');
      await writeLayoutFile();
      await addLocalRow(
        uuid: 'u1',
        fileSize: 1234,
        matchKey: computeMatchKey(
          artist: 'Artist',
          album: 'Album',
          title: 'Track',
          durationMs: 200000,
        ),
        serverSongId: 'srvA:raw1',
      );

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 0);
      expect(songIds, {'srvA:raw1'});
    });

    test('the provenance layout path matches a file the scanner has not indexed', () async {
      await seedSong(id: 'srvA:raw1');
      final file = await writeLayoutFile();
      await FolderProvenanceRepository(
        database: database,
      ).record(temp.path, 'srvA');

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 1);
      expect(songIds, isEmpty);
      expect(downloader.isDownloaded('srvA:raw1'), isTrue);
      expect(downloader.getPath('srvA:raw1'), file.path);
      // no row to stamp and no link to write; the next scan creates the row
      expect(await rowByUuid('u1'), isNull);
      expect(await matchedSongs(), 0);
    });

    test('the provenance layout path matches and stamps an unlinked row', () async {
      await seedSong(id: 'srvA:raw1');
      await writeLayoutFile();
      await addLocalRow(uuid: 'u1', fileSize: 1234);
      await FolderProvenanceRepository(
        database: database,
      ).record(temp.path, 'srvA');

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 1);
      expect((await rowByUuid('u1'))!.serverSongId, 'srvA:raw1');
      expect(
        await SongLinkRepository(
          database: database,
        ).localUuidForServerSong('srvA', 'raw1'),
        'u1',
      );
      expect(await matchedSongs(), 1);
    });

    test('a folder bound to another server does not match by path', () async {
      await seedSong(id: 'srvA:raw1');
      await writeLayoutFile();
      await FolderProvenanceRepository(
        database: database,
      ).record(temp.path, 'srvB');

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 0);
      expect(songIds, {'srvA:raw1'});
    });

    test('a stored format the quality no longer asks for is re-fetched', () async {
      // the song is a FLAC source: the compressed quality asks for the
      // mp3:320 transcode, so an 'original' record is a format mismatch
      await seedSong(id: 'srvA:raw1', contentType: 'audio/flac');
      await writeLayoutFile();
      await addLocalRow(uuid: 'u1', fileSize: 1234);
      await SongLinkRepository(database: database).linkExact(
        localUuid: 'u1',
        serverConfigId: 'srvA',
        serverSongId: 'raw1',
      );

      final downloader = await makeReadyDownloader();
      final mismatched = {'srvA:raw1'};
      expect(
        await downloader.matchCachedSongs(mismatched, {
          'srvA:raw1': downloadFormatKey(
            mode: DownloadMode.plain,
            params: const {},
          ),
        }),
        0,
      );
      expect(mismatched, {'srvA:raw1'});

      final matching = {'srvA:raw1'};
      expect(
        await downloader.matchCachedSongs(matching, {
          'srvA:raw1': downloadFormatKey(
            mode: DownloadMode.stream,
            params: const {'format': 'mp3', 'maxBitRate': '320'},
          ),
        }),
        1,
      );
      expect(matching, isEmpty);
    });

    test('local and unscoped ids are never matched', () async {
      await writeLayoutFile();
      final downloader = await makeReadyDownloader();
      final songIds = {'${AuthRepository.localServerId}:raw1', 'raw1'};
      expect(await downloader.matchCachedSongs(songIds, {}), 0);
      expect(songIds, {'${AuthRepository.localServerId}:raw1', 'raw1'});
    });

    test('one missing song of two does not hold back the matched one', () async {
      await seedSong(id: 'srvA:raw1');
      await seedSong(id: 'srvA:raw2', title: 'Second');
      await writeLayoutFile();
      await addLocalRow(uuid: 'u1', fileSize: 1234);
      await SongLinkRepository(database: database).linkExact(
        localUuid: 'u1',
        serverConfigId: 'srvA',
        serverSongId: 'raw1',
      );

      final downloader = await makeReadyDownloader();
      final songIds = {'srvA:raw1', 'srvA:raw2'};
      expect(await downloader.matchCachedSongs(songIds, {}), 1);
      expect(songIds, {'srvA:raw2'});
      expect(downloader.isDownloaded('srvA:raw1'), isTrue);
      expect(downloader.isDownloaded('srvA:raw2'), isFalse);
    });
  });
}