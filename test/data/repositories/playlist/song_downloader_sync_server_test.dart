/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/playlist/downloader_storage.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/exceptions.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

/// The layout path the sync would write the seeded song to.
const layoutPath = 'Artist/Album (2020)/01 - Track.mp3';

/// A user file in the sync folder the app did not write: it must survive
/// every cache operation.
const userFilePath = 'user/keep.mp3';

class _DelegatingStorage implements PersistentStorage {
  late PersistentStorage delegate;

  @override
  Future<void> initialize() => delegate.initialize();

  @override
  Future<void> storeTaskRecord(TaskRecord record) =>
      delegate.storeTaskRecord(record);

  @override
  Future<TaskRecord?> retrieveTaskRecord(String taskId) =>
      delegate.retrieveTaskRecord(taskId);

  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() =>
      delegate.retrieveAllTaskRecords();

  @override
  Future<void> removeTaskRecord(String? taskId) =>
      delegate.removeTaskRecord(taskId);

  @override
  Future<void> storePausedTask(Task task) => delegate.storePausedTask(task);

  @override
  Future<Task?> retrievePausedTask(String taskId) =>
      delegate.retrievePausedTask(taskId);

  @override
  Future<List<Task>> retrieveAllPausedTasks() =>
      delegate.retrieveAllPausedTasks();

  @override
  Future<void> removePausedTask(String? taskId) =>
      delegate.removePausedTask(taskId);

  @override
  Future<void> storeResumeData(ResumeData resumeData) =>
      delegate.storeResumeData(resumeData);

  @override
  Future<ResumeData?> retrieveResumeData(String taskId) =>
      delegate.retrieveResumeData(taskId);

  @override
  Future<List<ResumeData>> retrieveAllResumeData() =>
      delegate.retrieveAllResumeData();

  @override
  Future<void> removeResumeData(String? taskId) =>
      delegate.removeResumeData(taskId);

  @override
  Future<(String, int)> get storedDatabaseVersion =>
      delegate.storedDatabaseVersion;

  @override
  (String, int) get currentDatabaseVersion => delegate.currentDatabaseVersion;
}

/// The sync-server picker and the demotion it drives: the offline library is
/// a cache of ONE server, changing the server asks once what happens to the
/// existing cache (keep as custom files, or delete and re-sync), and a song
/// the server reports as gone is demoted to a custom file.
void main() {
  final storageDelegate = _DelegatingStorage();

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
    // the plugin surface the sync pass touches: setSyncServer fires an
    // update, which must run to completion instead of hitting a missing plugin
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'),
          (call) async => ['wifi'],
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.bbflight.background_downloader'),
          (call) async {
            if (call.method == 'enqueueAll') {
              final args = call.arguments as List<dynamic>;
              final list = jsonDecode(args[0] as String) as List<dynamic>;
              return List<bool>.filled(list.length, true);
            }
            if (call.method == 'cancelTasksWithIds') {
              return true;
            }
            return null;
          },
        );
    // the singleton takes its storage on the very first call only; the
    // delegating storage follows each test's database from setUp on
    final bootDatabase = db.Database(NativeDatabase.memory());
    storageDelegate.delegate = DownloaderStorage(db: bootDatabase);
    FileDownloader(persistentStorage: storageDelegate);
    addTearDown(() => bootDatabase.close());
  });

  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.bbflight.background_downloader'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'),
          null,
        );
  });

  late Directory temp;
  late db.Database database;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockSubsonicRepository repo;
  late KeyValueRepository keyValue;
  late MockFavoritesRepository favorites;
  late FolderProvenanceRepository provenance;
  late SongLinkRepository links;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('downloader_sync_server');
    database = db.Database(NativeDatabase.memory());
    storageDelegate.delegate = DownloaderStorage(db: database);
    keyValue = KeyValueRepository(database: database);
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    favorites = MockFavoritesRepository();
    provenance = FolderProvenanceRepository(database: database);
    links = SongLinkRepository(database: database);
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    when(() => auth.connectionFor(any())).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    when(() => auth.activeServerId).thenReturn("srvA");
    when(() => auth.servers).thenReturn([
      ServerConfig(
        id: AuthRepository.localServerId,
        label: "Local library",
        uri: Uri.parse("local://"),
        isLocal: true,
      ),
      ServerConfig(
        id: "srvA",
        label: "Server A",
        uri: Uri.parse("http://a.example:4533"),
      ),
      ServerConfig(
        id: "srvB",
        label: "Server B",
        uri: Uri.parse("http://b.example:4533"),
      ),
    ]);
    when(() => auth.isServerAuthenticated(any())).thenAnswer((invocation) {
      final id = invocation.positionalArguments.single as String;
      return id == "srvA" || id == "srvB";
    });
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
      localFormat: (id) async => null,
      cancelGroup: () async {},
      defaultDir: () async => temp.path,
    );
    await downloader.resolveSyncFolder();
    return downloader;
  }

  /// A cached song of srvA: the stored server row, the mapped local row, its
  /// link, the folder binding and the file on disk.
  Future<void> seedServerCache(SongDownloader downloader) async {
    await database.managers.songTable.create(
      (o) => o(
        id: 'srvA:raw1',
        coverId: '',
        title: 'Track',
        displayArtist: 'Artist',
        updated: DateTime.now(),
      ),
    );
    await database.managers.localSongsTable.create(
      (o) => o(
        uuid: 'u1',
        path: layoutPath,
        serverSongId: const Value('srvA:raw1'),
        lastModified: DateTime.now(),
        scannedAt: DateTime.now(),
      ),
    );
    await links.linkExact(
      localUuid: 'u1',
      serverConfigId: 'srvA',
      serverSongId: 'raw1',
    );
    await provenance.record(temp.path, 'srvA');
    // the song is genuinely requested offline: without the request the first
    // reconcile pass treats it as a song that left the library and deletes it
    await database.managers.songDownloadTable.create(
      (o) => o(songId: 'srvA:raw1', added: DateTime.now()),
    );
    final file = File(p.join(temp.path, p.joinAll(layoutPath.split('/'))));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(64, 7));
  }

  Future<File?> layoutFile() async {
    final file = File(p.join(temp.path, p.joinAll(layoutPath.split('/'))));
    return file.existsSync() ? file : null;
  }

  Future<db.LocalSongsTableData?> rowByUuid(String uuid) =>
      (database.select(
        database.localSongsTable,
      )..where((t) => t.uuid.equals(uuid))).getSingleOrNull();

  Future<List<db.SongLinksTableData>> allLinks() =>
      database.select(database.songLinksTable).get();

  test('setSyncServer stores the picked server', () async {
    final downloader = await makeReadyDownloader();

    final result = await downloader.setSyncServer('srvA');

    expect(result, isA<Ok<void>>());
    expect(downloader.syncServerConfigId, 'srvA');
    expect(
      await keyValue.loadString(SongDownloader.syncServerKey),
      'srvA',
    );
    await downloader.updateNow();
  });

  test('setSyncServer(null) removes the key', () async {
    final downloader = await makeReadyDownloader();
    await downloader.setSyncServer('srvA');
    await downloader.updateNow();

    final result = await downloader.setSyncServer(null);

    expect(result, isA<Ok<void>>());
    expect(downloader.syncServerConfigId, isNull);
    expect(await keyValue.loadString(SongDownloader.syncServerKey), isNull);
    await downloader.updateNow();
  });

  test('the first launch infers the server from the folder binding', () async {
    await provenance.record(temp.path, 'srvA');
    final downloader = await makeReadyDownloader();

    await downloader.loadSyncServer();

    expect(downloader.syncServerConfigId, 'srvA');
    expect(
      await keyValue.loadString(SongDownloader.syncServerKey),
      'srvA',
      reason: 'the inference is persisted, so it survives the next restart',
    );
  });

  test('without a binding the folder stays unscoped', () async {
    final downloader = await makeReadyDownloader();

    await downloader.loadSyncServer();

    expect(downloader.syncServerConfigId, isNull);
    expect(await keyValue.loadString(SongDownloader.syncServerKey), isNull);
  });

  test('changing the server keeps the old cache as custom files', () async {
    final downloader = await makeReadyDownloader();
    await seedServerCache(downloader);
    await downloader.setSyncServer('srvA');
    await downloader.updateNow();

    final result = await downloader.setSyncServer(
      'srvB',
      keepCacheAsCustom: true,
    );
    await downloader.updateNow();

    expect(result, isA<Ok<void>>());
    expect(downloader.syncServerConfigId, 'srvB');
    // the file and its row survive, unlinked: a custom user song now
    expect(await layoutFile(), isNotNull);
    final row = await rowByUuid('u1');
    expect(row, isNotNull);
    expect(row!.serverSongId, isNull);
    // the server attribution is gone
    expect(await allLinks(), isEmpty);
    expect(await provenance.serverForFolder(temp.path), isNull);
  });

  test('changing the server can delete the old cache and re-sync', () async {
    final downloader = await makeReadyDownloader();
    await seedServerCache(downloader);
    // a user file the app did not write, with no mapping row
    final userFile = File(p.join(temp.path, userFilePath));
    await userFile.parent.create(recursive: true);
    await userFile.writeAsBytes(List.filled(32, 3));
    await downloader.setSyncServer('srvA');
    await downloader.updateNow();

    final result = await downloader.setSyncServer(
      'srvB',
      keepCacheAsCustom: false,
    );
    await downloader.updateNow();

    expect(result, isA<Ok<void>>());
    // the sync's own file and row are gone
    expect(await layoutFile(), isNull);
    expect(await rowByUuid('u1'), isNull);
    expect(await allLinks(), isEmpty);
    expect(await provenance.serverForFolder(temp.path), isNull);
    // the user file is untouched
    expect(userFile.existsSync(), isTrue);
  });

  test('syncServerCacheConflict sees the server rows and links', () async {
    final downloader = await makeReadyDownloader();
    await seedServerCache(downloader);

    expect(await downloader.syncServerCacheConflict('srvA'), isTrue);
    expect(await downloader.syncServerCacheConflict('srvB'), isFalse);
  });

  test('syncServerOptions lists the authenticated non-local servers', () {
    // the options are read synchronously off the registry
    final downloader = SongDownloader(
      db: database,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: repo,
      keyValue: keyValue,
      favorites: favorites,
    );

    expect(downloader.syncServerOptions(), [
      (id: 'srvA', label: 'Server A'),
      (id: 'srvB', label: 'Server B'),
    ]);
  });

  test('a song the server reports gone is demoted to a custom file', () async {
    final downloader = await makeReadyDownloader();
    await seedServerCache(downloader);
    when(() => repo.getSong('srvA:raw1')).thenAnswer(
      (_) async =>
          const Result.error(
            SubsonicException(SubsonicErrorCode.notFound, 'gone'),
          ),
    );

    final uri = await downloader.downloadUriFor('srvA:raw1');

    expect(uri, isNull);
    // the file survives, the server attribution is gone
    expect(await layoutFile(), isNotNull);
    final row = await rowByUuid('u1');
    expect(row, isNotNull);
    expect(row!.serverSongId, isNull);
    expect(await allLinks(), isEmpty);
  });
}