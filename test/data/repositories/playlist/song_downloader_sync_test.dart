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
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/downloader_storage.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_store.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/data/services/database/converters/artist_ref_list_converter.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as path;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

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

Song makeSong(
  String id, {
  String? contentType,
  int? bitRate,
  String title = 'test',
  String displayArtist = '',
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
  size: null,
  suffix: null,
);

void main() {
  // The state API a native surface subscribes to: the global favorites sync
  // toggle, the per-item saved status, and the background sync progress. The
  // progress must always agree with [SongDownloader.offlineSongIds], the set
  // the next update enqueues, so the settings display cannot show a library
  // the downloader does not act on.

  final storageDelegate = _DelegatingStorage();
  var fileDownloaderInitialized = false;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'),
          (call) async => ['wifi'],
        );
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

  late db.Database database;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockSubsonicRepository repo;
  late KeyValueRepository keyValue;
  late MockFavoritesRepository favorites;

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    storageDelegate.delegate = DownloaderStorage(db: database);
    if (!fileDownloaderInitialized) {
      FileDownloader(persistentStorage: storageDelegate);
      fileDownloaderInitialized = true;
    }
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
    when(() => repo.getStarredSongs())
        .thenAnswer((_) async => const Result.ok(<Song>[]));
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

  tearDown(() async {
    await database.close();
  });

  SongDownloader makeDownloader({
    FavoritesRepository? favoritesRepository,
    Future<bool> Function(DownloadTask)? enqueue,
    Future<String> Function()? defaultDir,
    void Function()? syncPass,
  }) => SongDownloader(
    db: database,
    auth: auth,
    subsonic: subsonic,
    subsonicRepo: repo,
    keyValue: keyValue,
    favorites: favoritesRepository ?? favorites,
    enqueue: enqueue,
    defaultDir: defaultDir,
    syncPass: syncPass,
    taskLocation: defaultDir != null
        ? () async => (
            base: BaseDirectory.applicationSupport,
            directory: 'downloaded_songs',
          )
        : null,
  );

  Future<void> addSong(String id) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: "",
      title: id,
      displayArtist: "",
      updated: DateTime.now(),
    ),
  );

  /// A song the display can name, the way the favorites sync stores it.
  Future<void> addNamedSong(String id, String title, String artist) =>
      database.managers.songTable.create(
        (o) => o(
          id: id,
          coverId: "",
          title: title,
          displayArtist: artist,
          updated: DateTime.now(),
        ),
      );

  /// The task the platform reports for a song: the task id is the song id,
  /// as the sync builds it.
  DownloadTask taskFor(String id) => DownloadTask(
    group: "song_download",
    url: "http://music.example:4533/rest/download?id=$id",
    filename: id,
    taskId: id,
  );

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  /// Writes a favorite the way the favorites view model does: the repository
  /// stores the row without awaiting it, so the write is given a turn here.
  Future<void> star(FavoritesRepository favoritesRepository, String id) async {
    favoritesRepository.update(FavoriteType.song, id, DateTime.now());
    await settle();
  }

  Future<void> unstar(
    FavoritesRepository favoritesRepository,
    String id,
  ) async {
    favoritesRepository.update(FavoriteType.song, id, null);
    await settle();
  }

  /// A downloader whose enqueue succeeds, with an mp3 source stubbed.
  SongDownloader enqueueing() {
    when(() => repo.getSong('mp31')).thenAnswer(
      (_) async =>
          Result.ok(makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192)),
    );
    return makeDownloader(enqueue: (task) async => true);
  }

  test('local sync is available on native platforms', () {
    expect(makeDownloader().localSyncSupported, isTrue);
  });

  group('syncProgress', () {
    test('reports an empty library on a fresh client', () async {
      final downloader = makeDownloader();

      final progress = await downloader.syncProgress();

      expect(progress.total, 0);
      expect(progress.downloaded, 0);
      expect(progress.queued, 0);
      expect(progress.downloading, 0);
    });

    test('counts favorite songs once favorites sync is enabled', () async {
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final downloader = makeDownloader(
        favoritesRepository: favoritesRepository,
      );
      await addSong("fav1");
      await addSong("fav2");
      await star(favoritesRepository, "fav1");
      await star(favoritesRepository, "fav2");

      expect((await downloader.syncProgress()).total, 0);

      await downloader.setFavoritesDownload(true);

      final progress = await downloader.syncProgress();
      expect(progress.total, 2);
      expect(progress.remaining, 2);
      // enabling has not started moving anything yet
      expect(progress.queued, 0);
      expect(progress.downloading, 0);
    });

    test('the total drops when favorites sync is turned off', () async {
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final downloader = makeDownloader(
        favoritesRepository: favoritesRepository,
      );
      await addSong("fav1");
      await star(favoritesRepository, "fav1");
      await downloader.setFavoritesDownload(true);

      await downloader.setFavoritesDownload(false);

      expect((await downloader.syncProgress()).total, 0);
    });

    test('counts an individually downloaded song', () async {
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'single', added: DateTime.now()),
      );

      final progress = await makeDownloader().syncProgress();

      expect(progress.total, 1);
    });

    test('a song unstarred while sync is on leaves the total', () async {
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final downloader = makeDownloader(
        favoritesRepository: favoritesRepository,
      );
      await addSong("fav1");
      await addSong("fav2");
      await star(favoritesRepository, "fav1");
      await star(favoritesRepository, "fav2");
      await downloader.setFavoritesDownload(true);

      await unstar(favoritesRepository, "fav2");

      expect((await downloader.syncProgress()).total, 1);
    });

    test('a queued download counts as queued', () async {
      final downloader = enqueueing();

      await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      final progress = await downloader.syncProgress();
      expect(progress.total, 1);
      expect(progress.queued, 1);
      expect(progress.downloaded, 0);
    });

    test('a failed enqueue leaves no library', () async {
      when(() => repo.getSong('mp31')).thenAnswer(
        (_) async => Result.ok(
          makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
        ),
      );
      final downloader = makeDownloader(enqueue: (task) async => false);

      final result = await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      expect(result, isA<Err>());
      final progress = await downloader.syncProgress();
      expect(progress.total, 0);
    });

    test(
      'a status entry for a song that left the library is not counted',
      () async {
        final downloader = enqueueing();
        await downloader.toggleDownload(
          makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
        );

        // the row is the library membership; deleting it leaves the status map
        // holding an entry the next update prunes
        await database.managers.songDownloadTable
            .filter((f) => f.songId('mp31'))
            .delete();

        final progress = await downloader.syncProgress();
        expect(progress.total, 0);
        expect(progress.queued, 0);
      },
    );

    test('a paused task counts as paused, and running clears it', () async {
      final downloader = enqueueing();
      await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.paused),
      );

      final paused = await downloader.syncProgress();
      expect(paused.queued, 1);
      expect(paused.paused, 1);

      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.running),
      );

      final running = await downloader.syncProgress();
      expect(running.paused, 0);
      expect(running.downloading, 1);
    });

    test('a failed transfer counts as failed and leaves the queue', () async {
      final downloader = enqueueing();
      await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.failed),
      );

      final progress = await downloader.syncProgress();
      expect(progress.total, 1);
      expect(progress.queued, 0);
      expect(progress.failed, 1);
      expect(progress.remaining, 1);
    });

    test('a success clears the failure count', () async {
      final downloader = enqueueing();
      await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.failed),
      );
      // the same song retried and served: the cooldown ends
      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.running),
      );
      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.complete),
      );

      final progress = await downloader.syncProgress();
      expect(progress.downloaded, 1);
      expect(progress.failed, 0);
    });

    test('the target names the song in flight from the cached row', () async {
      await addNamedSong('mp31', 'Childhood', 'Radiohead');
      final downloader = enqueueing();
      await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.running),
      );

      final progress = await downloader.syncProgress();
      expect(progress.downloading, 1);
      expect(progress.target, (title: 'Childhood', artist: 'Radiohead'));
    });

    test('a song whose row is not cached has no target', () async {
      final downloader = enqueueing();
      await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('mp31'), TaskStatus.running),
      );

      final progress = await downloader.syncProgress();
      expect(progress.downloading, 1);
      expect(progress.target, isNull);
    });
  });

  group('collection sync', () {
    /// A song row carrying the album and artist links the offline library
    /// expands a collection through.
    Future<void> addCollectionSong(
      String id, {
      String? albumId,
      List<ArtistRef> artists = const [],
    }) => database.managers.songTable.create(
      (o) => o(
        id: id,
        coverId: "",
        title: id,
        displayArtist: "",
        updated: DateTime.now(),
        albumId: Value(albumId),
        artists: Value(artists),
      ),
    );

    /// A downloader that can serve every song's metadata and enqueue.
    SongDownloader collectionDownloader() {
      when(() => repo.getSong(any())).thenAnswer(
        (i) async => Result.ok(
          makeSong(
            i.positionalArguments[0] as String,
            contentType: 'audio/mpeg',
            bitRate: 192,
          ),
        ),
      );
      return makeDownloader(enqueue: (task) async => true);
    }

    test('an album sync joins its songs and records the request', () async {
      await addCollectionSong('s1', albumId: 'alb1');
      await addCollectionSong('s2', albumId: 'alb2');
      await addCollectionSong('s3');
      final downloader = collectionDownloader();

      final result = await downloader.setCollectionSync(
        SyncCollectionType.album,
        'alb1',
      );

      expect(result, isA<Ok>());
      expect(
        downloader.isCollectionSynced(SyncCollectionType.album, 'alb1'),
        isTrue,
      );
      final library = await downloader.offlineSongIds();
      expect(library, contains('s1'));
      expect(library, isNot(contains('s2')));
      expect(library, isNot(contains('s3')));

      // the request lives in the table, which init loads back into the set, so
      // the app comes back to it after a restart
      final rows = await database.managers.collectionDownloadTable.get();
      expect(rows.map((r) => r.id), contains('alb1'));
      expect(rows.single.type, SyncCollectionType.album.name);
    });

    test(
      'a recorded request loads back on restart, an unknown type does not',
      () async {
        final downloader = collectionDownloader();
        await downloader.setCollectionSync(SyncCollectionType.album, 'alb1');

        final rows = await database.managers.collectionDownloadTable.get();
        final restarted = collectionDownloader();
        restarted.loadSyncedCollections([
          ...rows,
          db.CollectionDownloadTableData(
            id: 'pl1',
            added: DateTime.now(),
            type: 'playlist',
          ),
        ]);

        expect(
          restarted.isCollectionSynced(SyncCollectionType.album, 'alb1'),
          isTrue,
        );
        expect(
          restarted.isCollectionSynced(SyncCollectionType.artist, 'pl1'),
          isFalse,
        );
      },
    );

    test('an artist sync matches the songs that name the artist', () async {
      await addCollectionSong(
        's1',
        artists: [ArtistRef(id: 'art1', name: 'One')],
      );
      await addCollectionSong(
        's2',
        artists: [ArtistRef(id: 'art2', name: 'Two')],
      );
      await addCollectionSong(
        's3',
        artists: [
          ArtistRef(id: 'art1', name: 'One'),
          ArtistRef(id: 'art2', name: 'Two'),
        ],
      );
      final downloader = collectionDownloader();

      await downloader.setCollectionSync(SyncCollectionType.artist, 'art1');

      final library = await downloader.offlineSongIds();
      expect(library, containsAll(['s1', 's3']));
      expect(library, isNot(contains('s2')));
    });

    test('removing a collection drops its songs from the library', () async {
      await addCollectionSong('s1', albumId: 'alb1');
      final downloader = collectionDownloader();
      await downloader.setCollectionSync(SyncCollectionType.album, 'alb1');
      expect(await downloader.offlineSongIds(), contains('s1'));

      await downloader.setCollectionSync(SyncCollectionType.album, 'alb1');

      expect(
        downloader.isCollectionSynced(SyncCollectionType.album, 'alb1'),
        isFalse,
      );
      expect(await downloader.offlineSongIds(), isNot(contains('s1')));
      expect(
        await database.managers.collectionDownloadTable.get(),
        isEmpty,
        reason: 'the request is gone from the table, not just the set',
      );
    });
  });

  test('per-item status tracks the download toggle', () async {
    final downloader = enqueueing();

    expect(downloader.getStatus('mp31'), DownloadStatus.none);

    await downloader.toggleDownload(
      makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
    );

    expect(downloader.getStatus('mp31'), DownloadStatus.enqueued);
    expect(downloader.isDownloaded('mp31'), isFalse);
  });

  // What the player asks before it decides between a local file and the
  // stream: only a completed transfer is offline playback. A queued song has
  // no file yet, so it must keep streaming instead of opening a path that
  // does not exist.
  test('a song that is only enqueued is not available offline yet', () async {
    final downloader = enqueueing();

    await downloader.toggleDownload(
      makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
    );

    expect(downloader.isEnqueued('mp31'), isTrue);
    expect(downloader.isDownloaded('mp31'), isFalse);
    expect(downloader.getPath('mp31'), isNull);
    final progress = await downloader.syncProgress();
    expect(progress.downloaded, 0);
    expect(progress.remaining, 1);
  });

  test('notifies listeners when the sync setting changes', () async {
    final downloader = makeDownloader();
    var changes = 0;
    downloader.addListener(() => changes++);

    await downloader.setFavoritesDownload(true);
    await downloader.setFavoritesDownload(true);

    expect(changes, 1);
    expect(downloader.downloadFavorites, isTrue);
  });

  test('offlineSongIds excludes local:<uuid> songs even when starred with downloadFavorites enabled', () async {
    final favoritesRepository = FavoritesRepository(
      auth: auth,
      subsonic: subsonic,
      database: database,
    );
    final downloader = makeDownloader(favoritesRepository: favoritesRepository);
    await addSong('srv1:s1');
    await addSong('local:local-uuid-1');
    await star(favoritesRepository, 'srv1:s1');
    await star(favoritesRepository, 'local:local-uuid-1');
    await downloader.setFavoritesDownload(true);

    final ids = await downloader.offlineSongIds();
    expect(ids, {'srv1:s1'});
  });

  test('updateNow skips a song whose downloadUriFor throws without aborting other valid songs', () async {
    final temp = Directory.systemTemp.createTempSync('sync-batch-test');
    addTearDown(() => temp.deleteSync(recursive: true));

    final enqueuedTaskIds = <String>[];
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
              for (final item in list) {
                enqueuedTaskIds.add(
                  (item as Map<String, dynamic>)['taskId'] as String,
                );
              }
              return List<bool>.filled(list.length, true);
            }
            if (call.method == 'cancelTasksWithIds') {
              return true;
            }
            return null;
          },
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.bbflight.background_downloader'),
            null,
          );
    });

    when(() => auth.connectionFor('srvGone'))
        .thenThrow(UnauthenticatedException());
    when(() => auth.connectionFor('srvOk')).thenReturn(
      Connection(
        baseUri: Uri.parse('http://ok.example:4533'),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    when(() => repo.getSong('srvGone:s1')).thenAnswer(
      (_) async => Result.ok(
        makeSong('srvGone:s1', contentType: 'audio/mpeg', bitRate: 192),
      ),
    );
    when(() => repo.getSong('srvOk:s2')).thenAnswer(
      (_) async => Result.ok(
        makeSong('srvOk:s2', contentType: 'audio/mpeg', bitRate: 192),
      ),
    );

    await database.managers.songDownloadTable.create(
      (o) => o(songId: 'srvGone:s1', added: DateTime.now()),
    );
    await database.managers.songDownloadTable.create(
      (o) => o(songId: 'srvOk:s2', added: DateTime.now()),
    );

    final downloader = makeDownloader(defaultDir: () async => temp.path);
    await downloader.reconcileSyncFolder(const []);
    await downloader.updateNow();

    expect(enqueuedTaskIds, ['srvOk:s2']);
    expect(downloader.getStatus('srvOk:s2'), DownloadStatus.enqueued);
  });

  test(
    'updateNow finalizes an already-staged .part file for a complete record without re-enqueuing',
    () async {
      final temp = Directory.systemTemp.createTempSync('sync-staged-recover');
      addTearDown(() => temp.deleteSync(recursive: true));

      final enqueuedTaskIds = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.bbflight.background_downloader'),
            (call) async {
              if (call.method == 'enqueueAll') {
                final args = call.arguments as List<dynamic>;
                final list = jsonDecode(args[0] as String) as List<dynamic>;
                for (final item in list) {
                  enqueuedTaskIds.add(
                    (item as Map<String, dynamic>)['taskId'] as String,
                  );
                }
                return List<bool>.filled(list.length, true);
              }
              return true;
            },
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('com.bbflight.background_downloader'),
              null,
            );
      });

      const songId = 'srv1:staged1';
      await addSong(songId);
      await database.managers.songDownloadTable.create(
        (o) => o(songId: songId, added: DateTime.now()),
      );

      final staging = File(path.join(temp.path, syncStagingFilename(songId)));
      staging.writeAsBytesSync(
        File(
          'test/fixtures/local_library/Test Artist/Second Album (2021)/01 - Alpha.mp3',
        ).readAsBytesSync(),
      );
      final orphanTmp = File(path.join(temp.path, 'stale.999.tmp'))
        ..writeAsBytesSync([1, 2, 3]);

      await storageDelegate.storeTaskRecord(
        TaskRecord(
          DownloadTask(
            group: 'song_download',
            url: 'http://music.example:4533/rest/stream?id=staged1&format=mp3&maxBitRate=320',
            filename: syncStagingFilename(songId),
            taskId: songId,
          ),
          TaskStatus.complete,
          1.0,
          staging.lengthSync(),
        ),
      );

      final downloader = makeDownloader(defaultDir: () async => temp.path);
      await downloader.reconcileSyncFolder(const []);
      expect(orphanTmp.existsSync(), isFalse);

      await downloader.updateNow();

      expect(enqueuedTaskIds, isEmpty);
      expect(downloader.getStatus(songId), DownloadStatus.downloaded);
      expect(downloader.getPath(songId), isNotNull);
      expect(staging.existsSync(), isFalse);
    },
  );

  test(
    'setSyncOnMobileData persists, flips requiresWiFi, and re-enqueues pending Wi-Fi tasks',
    () async {
      final temp = Directory.systemTemp.createTempSync('sync-mobile-data');
      addTearDown(() => temp.deleteSync(recursive: true));

      final enqueued = <Map<String, dynamic>>[];
      final canceled = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.bbflight.background_downloader'),
            (call) async {
              if (call.method == 'enqueueAll') {
                final args = call.arguments as List<dynamic>;
                final list = jsonDecode(args[0] as String) as List<dynamic>;
                for (final item in list) {
                  enqueued.add(Map<String, dynamic>.from(item as Map));
                }
                return List<bool>.filled(list.length, true);
              }
              if (call.method == 'cancelTasksWithIds') {
                final ids = (call.arguments as List<dynamic>).cast<String>();
                canceled.addAll(ids);
                return true;
              }
              return true;
            },
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('com.bbflight.background_downloader'),
              null,
            );
      });

      const songId = 'srv1:m1';
      await addSong(songId);
      when(() => auth.connectionFor('srv1')).thenReturn(
        Connection(
          baseUri: Uri.parse('http://music.example:4533'),
          auth: MockSubsonicAuth(),
          supportsPost: false,
        ),
      );
      when(() => repo.getSong(songId)).thenAnswer(
        (_) async => Result.ok(
          makeSong(songId, contentType: 'audio/mpeg', bitRate: 192),
        ),
      );
      await database.managers.songDownloadTable.create(
        (o) => o(songId: songId, added: DateTime.now()),
      );

      // Existing paused Wi-Fi-only task in the plugin DB.
      await storageDelegate.storeTaskRecord(
        TaskRecord(
          DownloadTask(
            group: 'song_download',
            url: 'http://music.example:4533/rest/stream?id=m1&format=mp3&maxBitRate=320',
            filename: syncStagingFilename(songId),
            requiresWiFi: true,
            taskId: songId,
          ),
          TaskStatus.paused,
          0.0,
          -1,
        ),
      );

      final downloader = makeDownloader(
        defaultDir: () async => temp.path,
        syncPass: () {},
      );
      await downloader.reconcileSyncFolder(const []);
      expect(downloader.syncOnMobileData, isFalse);
      expect(downloader.hasCustomSettings, isFalse);

      final res = await downloader.setSyncOnMobileData(true);
      expect(res, isA<Ok>());
      expect(downloader.syncOnMobileData, isTrue);
      expect(downloader.hasCustomSettings, isTrue);
      expect(await keyValue.loadBool(SongDownloader.syncOnMobileDataKey), isTrue);

      await downloader.updateNow();

      expect(canceled, [songId]);
      expect(enqueued, hasLength(1));
      expect(enqueued.single['taskId'], songId);
      expect(enqueued.single['requiresWiFi'], isFalse);

      await downloader.resetSyncSettings();
      expect(downloader.syncOnMobileData, isFalse);
      expect(
        await keyValue.loadBool(SongDownloader.syncOnMobileDataKey),
        isFalse,
      );
    },
  );

  test(
    'setFavoriteAlbumsDownload includes tracks from starred remote albums and excludes local albums',
    () async {
      final downloader = makeDownloader(syncPass: () {});
      await database.managers.songTable.create(
        (o) => o(
          id: 'srv1:s1',
          coverId: '',
          title: 'Remote Album Track',
          displayArtist: 'Artist',
          albumId: const Value('srv1:al1'),
          updated: DateTime.now(),
        ),
      );
      await database.managers.songTable.create(
        (o) => o(
          id: 'local:ls1',
          coverId: '',
          title: 'Local Album Track',
          displayArtist: 'Artist',
          albumId: const Value('local:lal1'),
          updated: DateTime.now(),
        ),
      );
      await database.managers.favoritesTable.create(
        (o) => o(
          id: 'srv1:al1',
          type: FavoriteType.album.name,
          starred: DateTime.now(),
        ),
      );
      await database.managers.favoritesTable.create(
        (o) => o(
          id: 'local:lal1',
          type: FavoriteType.album.name,
          starred: DateTime.now(),
        ),
      );
      when(() => repo.getAlbums(AlbumsSortMode.starred, 500, 0)).thenAnswer(
        (_) async => Result.ok([
          Album(
            id: 'srv1:al1',
            coverId: '',
            name: 'Starred Album',
            displayArtist: 'Artist',
            artists: const [],
            discTitles: const {},
            releaseType: ReleaseType.album,
            songCount: 1,
            releaseDate: null,
            originalDate: null,
            version: null,
            musicBrainzId: null,
            songs: null,
          ),
        ]),
      );
      when(() => repo.getAlbum('srv1:al1')).thenAnswer(
        (_) async => Result.ok(
          Album(
            id: 'srv1:al1',
            coverId: '',
            name: 'Starred Album',
            displayArtist: 'Artist',
            artists: const [],
            discTitles: const {},
            releaseType: ReleaseType.album,
            songCount: 1,
            releaseDate: null,
            originalDate: null,
            version: null,
            musicBrainzId: null,
            songs: const [],
          ),
        ),
      );

      expect(await downloader.offlineSongIds(), isEmpty);

      final onRes = await downloader.setFavoriteAlbumsDownload(true);
      expect(onRes, isA<Ok>());
      expect(downloader.downloadFavoriteAlbums, isTrue);
      expect(downloader.hasCustomSettings, isTrue);
      expect(await downloader.offlineSongIds(), {'srv1:s1'});
      verify(() => repo.getAlbum('srv1:al1')).called(1);

      final offRes = await downloader.setFavoriteAlbumsDownload(false);
      expect(offRes, isA<Ok>());
      expect(downloader.downloadFavoriteAlbums, isFalse);
      expect(await downloader.offlineSongIds(), isEmpty);
    },
  );
}
