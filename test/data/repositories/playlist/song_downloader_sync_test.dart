/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

Song makeSong(
  String id, {
  String? contentType,
  int? bitRate,
  String title = 'test',
  String displayArtist = '',
}) =>
    Song(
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

  setUpAll(() {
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
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    keyValue = KeyValueRepository(database: database);
    favorites = MockFavoritesRepository();
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    when(
      () => repo.getStarredSongs(),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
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
  }) => SongDownloader(
    db: database,
    auth: auth,
    subsonic: subsonic,
    subsonicRepo: repo,
    keyValue: keyValue,
    favorites: favoritesRepository ?? favorites,
    enqueue: enqueue,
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
  DownloadTask taskFor(String id) =>
      DownloadTask(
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

  Future<void> unstar(FavoritesRepository favoritesRepository, String id) async {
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
      expect(progress.active, isFalse);
    });

    test('counts favorite songs once favorites sync is enabled', () async {
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final downloader = makeDownloader(favoritesRepository: favoritesRepository);
      await addSong("fav1");
      await addSong("fav2");
      await star(favoritesRepository, "fav1");
      await star(favoritesRepository, "fav2");

      expect((await downloader.syncProgress()).total, 0);

      await downloader.setFavoritesDownload(true);

      final progress = await downloader.syncProgress();
      expect(progress.total, 2);
      expect(progress.remaining, 2);
      expect(progress.active, isFalse);
    });

    test('the total drops when favorites sync is turned off', () async {
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final downloader = makeDownloader(favoritesRepository: favoritesRepository);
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
      final downloader = makeDownloader(favoritesRepository: favoritesRepository);
      await addSong("fav1");
      await addSong("fav2");
      await star(favoritesRepository, "fav1");
      await star(favoritesRepository, "fav2");
      await downloader.setFavoritesDownload(true);

      await unstar(favoritesRepository, "fav2");

      expect((await downloader.syncProgress()).total, 1);
    });

    test('a queued download makes the progress active', () async {
      final downloader = enqueueing();

      await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      final progress = await downloader.syncProgress();
      expect(progress.total, 1);
      expect(progress.queued, 1);
      expect(progress.downloaded, 0);
      expect(progress.active, isTrue);
    });

    test('a failed enqueue leaves the progress inactive', () async {
      when(() => repo.getSong('mp31')).thenAnswer(
        (_) async =>
            Result.ok(makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192)),
      );
      final downloader = makeDownloader(enqueue: (task) async => false);

      final result = await downloader.toggleDownload(
        makeSong('mp31', contentType: 'audio/mpeg', bitRate: 192),
      );

      expect(result, isA<Err>());
      final progress = await downloader.syncProgress();
      expect(progress.total, 0);
      expect(progress.active, isFalse);
    });

    test('a status entry for a song that left the library is not counted', () async {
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
      expect(progress.active, isFalse);
    });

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
      expect(paused.active, isTrue);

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

  test('a song outside the offline library has no local file', () async {
    final downloader = makeDownloader();

    expect(downloader.isDownloaded('mp31'), isFalse);
    expect(downloader.getPath('mp31'), isNull);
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
}
