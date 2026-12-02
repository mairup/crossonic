/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_folder_wiring.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

/// The folder wiring: the sync folder IS the local library folder, so a folder
/// change reported by the downloader must update [LocalLibrarySource], index
/// the new folder, and only then run the home-refresh callback. A change that
/// is not a change (the same folder, the startup resolution) must not scan.
void main() {
  late db.Database database;
  late KeyValueRepository keyValue;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockSubsonicRepository subsonicRepo;
  late Directory tmpRoot;
  late Directory pickedDir;

  setUpAll(() {
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(
      Connection(baseUri: Uri(), auth: MockSubsonicAuth(), supportsPost: false),
    );
    registerFallbackValue(<String, Iterable<String>>{});
  });

  setUp(() async {
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    subsonicRepo = MockSubsonicRepository();
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    when(() => auth.activeServerId).thenReturn("server");
    when(
      () => subsonic.generateQuery(
        any(),
        any(),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenAnswer(
      (i) => i.positionalArguments[0] as Map<String, Iterable<String>>,
    );
    tmpRoot = Directory.systemTemp.createTempSync('folder-wiring');
    pickedDir = Directory(p.join(tmpRoot.path, 'Music'))..createSync();
    // two fixture files so a real scan indexes them
    final album = Directory(
      p.join(pickedDir.path, 'Test Artist/Second Album (2021)'),
    )..createSync(recursive: true);
    File(p.join(album.path, '01 - Alpha.mp3')).writeAsBytesSync(
      File(
        'test/fixtures/local_library/Test Artist/Second Album (2021)/01 - Alpha.mp3',
      ).readAsBytesSync(),
    );
    File(p.join(album.path, '02 - Beta.ogg')).writeAsBytesSync(
      File(
        'test/fixtures/local_library/Test Artist/Second Album (2021)/02 - Beta.ogg',
      ).readAsBytesSync(),
    );
  });

  tearDown(() async {
    await database.close();
    tmpRoot.deleteSync(recursive: true);
  });

  SongDownloader makeDownloader() => SongDownloader(
    db: database,
    auth: auth,
    subsonic: subsonic,
    subsonicRepo: subsonicRepo,
    keyValue: keyValue,
    favorites: MockFavoritesRepository(),
    defaultDir: () async => p.join(tmpRoot.path, 'app-own'),
    androidBase: () async => tmpRoot.path,
    cancelGroup: () async {},
    syncPass: () {},
    saf: FakeSaf(),
  );

  LocalLibrarySource makeLibrary() => LocalLibrarySource(database: database);

  Future<int> indexedRows() async {
    final rows = await database
        .customSelect(
          "SELECT count(*) AS n FROM local_songs WHERE state = 'indexed'",
        )
        .getSingle();
    return rows.read<int>('n');
  }

  Future<void> pollUntil(bool Function() condition, {int seconds = 10}) async {
    final deadline = DateTime.now().add(Duration(seconds: seconds));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('condition not met in time');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  test(
    'a picked folder updates the library, indexes it, and refreshes home',
    () async {
      final downloader = makeDownloader();
      final library = makeLibrary();
      final scans = <String>[];
      wireLocalLibraryToSyncFolder(
        downloader: downloader,
        library: library,
        onScan: () => scans.add('scan'),
      );

      final result = await downloader.setSyncFolder(pickedDir.path);
      expect(result, isA<Ok<void>>());

      expect(library.folder, pickedDir.path);
      await pollUntil(() => scans.isNotEmpty);
      expect(await indexedRows(), 2);
      expect(scans, ['scan']);
      // the index carries the picked files, which is what browsing reads
      expect(library.isDownloaded('local:not-a-real-uuid'), isFalse);
      final rows = await database.select(database.localSongsTable).get();
      expect(
        rows.map((r) => p.basename(r.path)),
        containsAll(['01 - Alpha.mp3', '02 - Beta.ogg']),
      );
    },
  );

  test('a change that is not a change does not scan (startup resolution, re-applying the same folder)', () async {
    final downloader = makeDownloader();
    final library = makeLibrary();
    final scans = <String>[];
    wireLocalLibraryToSyncFolder(
      downloader: downloader,
      library: library,
      onScan: () => scans.add('scan'),
    );

    expect(await downloader.setSyncFolder(pickedDir.path), isA<Ok<void>>());
    await pollUntil(() => scans.isNotEmpty);

    // the same folder again: nothing to move, nothing to re-index
    expect(await downloader.setSyncFolder(pickedDir.path), isA<Ok<void>>());
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(scans, ['scan']);
    expect(library.folder, pickedDir.path);
  });

  test('moving to a second folder re-indexes the new folder', () async {
    final downloader = makeDownloader();
    final library = makeLibrary();
    final scans = <String>[];
    wireLocalLibraryToSyncFolder(
      downloader: downloader,
      library: library,
      onScan: () => scans.add('scan'),
    );

    expect(await downloader.setSyncFolder(pickedDir.path), isA<Ok<void>>());
    await pollUntil(() => scans.length == 1);

    final other = Directory(p.join(tmpRoot.path, 'Other'))..createSync();
    File(p.join(other.path, '01 - Solo.mp3')).writeAsBytesSync(
      File(
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/01 - Solo.mp3',
      ).readAsBytesSync(),
    );
    expect(await downloader.setSyncFolder(other.path), isA<Ok<void>>());
    await pollUntil(() => scans.length == 2);

    expect(library.folder, other.path);
    final rows = await database.select(database.localSongsTable).get();
    expect(rows.map((r) => p.basename(r.path)), ['01 - Solo.mp3']);
  });
}

class FakeSaf extends Fake implements SyncFolderSafClient {}
