/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

const _defaultQueueId = "crossonic_default";
const _currentSongKey = "queue_manager.current_song";
const _currentQueueKey = "queue_manager.current_queue";

Song makeSong(String id) => Song(
      id: id,
      coverId: 'cover-$id',
      title: 'Song $id',
      displayArtist: 'Artist',
      artists: const [],
      album: null,
      genres: const [],
      duration: null,
      bpm: null,
      trackNr: null,
      discNr: null,
      trackGain: null,
      albumGain: null,
      fallbackGain: null,
      originalDate: null,
      releaseDate: null,
      contentType: null,
      sampleRate: null,
      bitDepth: null,
      bitRate: null,
    );

/// The startup recovery contract: a stale pointer in the key-value store
/// (a song or queue row deleted by a server removal, a folder rescan, or a
/// database wipe) must never throw inside [QueueManager.init] — that used
/// to end in a black screen because no first frame was ever built.
void main() {
  late Database db;
  late KeyValueRepository keyValue;
  late SongRepository songRepository;

  QueueManager buildManager() => QueueManager(
        db: db,
        songRepo: songRepository,
        keyValue: keyValue,
      );

  Future<void> storeSong(Song song) async {
    await db.managers.songTable.create(
      (o) => o(
        id: song.id,
        coverId: song.coverId,
        title: song.title,
        displayArtist: song.displayArtist,
        updated: DateTime.now(),
      ),
    );
  }

  setUp(() {
    db = Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: db);
    songRepository = SongRepository(db: db, favorites: MockFavoritesRepository());
  });

  tearDown(() async {
    await db.close();
  });

  test("a stale current_song_id starts with no current song and clears the pointer", () async {
    await storeSong(makeSong("s1"));
    // the saved current song was deleted (server removal, rescan)
    await keyValue.store(_currentSongKey, "deleted-song");

    final queue = buildManager();
    await queue.init();

    expect(queue.current.value, isNull);
    expect(await keyValue.loadString(_currentSongKey), isNull);
    expect(queue.currentQueueId, _defaultQueueId);
  });

  test("a missing current queue falls back to the default queue", () async {
    await storeSong(makeSong("s1"));
    final first = buildManager();
    await first.init();
    await first.addAll([makeSong("s1")], false);
    await first.createNewQueue("named");
    expect(first.currentQueueId, isNot(_defaultQueueId));

    // the named queue row is gone but the pointer still names it
    await db.managers.queueTable
        .filter((f) => f.id(first.currentQueueId))
        .delete();

    final queue = buildManager();
    await queue.init();

    expect(queue.currentQueueId, _defaultQueueId);
    expect(await keyValue.loadString(_currentQueueKey), isNull);
  });

  test("init recreates the default queue after a database wipe", () async {
    final first = buildManager();
    await first.init();

    await db.clearAll();

    final queue = buildManager();
    await queue.init();
    expect(queue.currentQueueId, _defaultQueueId);
    expect(queue.length, 0);
  });

  test("createNewQueue with a missing current queue falls back to the default", () async {
    await storeSong(makeSong("s1"));
    final queue = buildManager();
    await queue.init();
    await queue.addAll([makeSong("s1")], false);

    // the queue the new one would be copied from is gone
    await db.managers.queueTable
        .filter((f) => f.id(_defaultQueueId))
        .delete();

    final created = await queue.createNewQueue("second");

    expect(created.name, "second");
    expect(queue.currentQueueId, created.id);
    // the default queue is back, so later switches cannot strand it
    final queues = await queue.getQueues();
    expect(queues.any((q) => q.id == _defaultQueueId), isTrue);
  });

  test("switchQueue to an unknown queue falls back to the default", () async {
    await storeSong(makeSong("s1"));
    final queue = buildManager();
    await queue.init();
    await queue.addAll([makeSong("s1")], false);

    await queue.switchQueue("ghost-queue");

    expect(queue.currentQueueId, _defaultQueueId);
    expect(queue.length, 1);
  });

  test("init survives a priority song row whose song was deleted", () async {
    // FK enforcement would reject the dangling row; the hardening exists
    // for states that slip through (migrations run with foreign_keys off,
    // manual DB surgery), so simulate exactly that
    await db.customStatement("PRAGMA foreign_keys = OFF");
    await storeSong(makeSong("s1"));
    await storeSong(makeSong("s2"));
    final first = buildManager();
    await first.init();
    // a priority row pointing at s1
    await db.managers.priorityQueueSongTable.create(
      (o) => o(index: 0, songId: "s1"),
    );
    // the current pointer names a song that still exists
    await keyValue.store(_currentSongKey, "s2");

    // the priority row outlives its song
    await db.managers.songTable.filter((f) => f.id("s1")).delete();

    final queue = buildManager();
    await queue.init();

    // restoring the current song calls into the next-song lookup, which
    // must tolerate the deleted priority song instead of throwing
    expect(queue.current.value?.id, "s2");
    expect(queue.priorityLength, 1);
  });

  test("init survives a regular queue row whose song was deleted", () async {
    // see the priority test: FK off to construct the dangling-row state
    await db.customStatement("PRAGMA foreign_keys = OFF");
    await storeSong(makeSong("s1"));
    await storeSong(makeSong("s2"));
    await storeSong(makeSong("s3"));
    final first = buildManager();
    await first.init();
    await first.addAll([makeSong("s1"), makeSong("s2")], false);

    // both queued songs are deleted; the current song pointer names a
    // song that still exists but is not queued
    await db.managers.songTable.filter((f) => f.id("s1")).delete();
    await db.managers.songTable.filter((f) => f.id("s2")).delete();
    await db.managers.queueTable
        .filter((f) => f.id(_defaultQueueId))
        .update((o) => o(currentIndex: const Value(-1)));
    await keyValue.store(_currentSongKey, "s3");

    final queue = buildManager();
    await queue.init();

    expect(queue.current.value?.id, "s3");
    expect(queue.length, 2);
  });
}