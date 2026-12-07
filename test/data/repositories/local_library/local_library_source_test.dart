/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const fixturePath = 'test/fixtures/local_library';
const openingPath = 'Test Artist/First Album (2019)/01 - Opening Track.mp3';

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

/// The fingerprint persisted for [folder] in `local_scan_state`, null when the
/// folder has no scan state row.
Future<String?> persistedFingerprint(
  db.Database database,
  String folder,
) async {
  final row = await (database.select(
    database.localScanStateTable,
  )..where((t) => t.folderKey.equals(folder))).getSingleOrNull();
  return row?.fingerprint;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory music;
  late db.Database database;
  late LocalLibrarySource library;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('local_library_source_test');
    music = Directory(p.join(temp.path, 'music'));
    copyDirectory(Directory(fixturePath), music);
    database = db.Database(NativeDatabase.memory());
    library = LocalLibrarySource(database: database, folder: music.path);
    await library.scan();
  });

  tearDown(() async {
    // the resume tests close the database themselves to prove a check that
    // finds nothing changed never touches it
    try {
      await database.close();
    } catch (_) {}

    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<String> uuidFor(String path) async {
    final row = await (database.select(
      database.localSongsTable,
    )..where((t) => t.path.equals(path))).getSingle();
    return row.uuid;
  }

  test('a scanned local song is reported as downloaded', () async {
    final scoped = scopeId('local', await uuidFor(openingPath));

    expect(library, isA<LocalSongSource>());
    expect(library.isDownloaded(scoped), isTrue);
  });

  test('the path of an indexed local song is its file on disk', () async {
    final scoped = scopeId('local', await uuidFor(openingPath));

    expect(library.getPath(scoped), p.join(music.path, openingPath));
    expect(library.getPath(scoped), await library.localPathFor(scoped));
  });

  test('an id without an index row is not downloaded and has no path', () {
    final scoped = scopeId('local', 'missing');

    expect(library.isDownloaded(scoped), isFalse);
    expect(library.getPath(scoped), isNull);
  });

  test(
    'a composite source plays the local library song from its file',
    () async {
      final scoped = scopeId('local', await uuidFor(openingPath));
      final composite = CompositeLocalSource([library]);

      expect(composite.isDownloaded(scoped), isTrue);
      expect(composite.getPath(scoped), p.join(music.path, openingPath));
    },
  );

  group('rescan on resume', () {
    test('a fresh instance does not rescan an unchanged folder', () async {
      // setUp scanned, so the folder's fingerprint and root signature are
      // persisted; a restart that reads the same database must recognise the
      // folder as unchanged instead of walking it again
      final checked = LocalLibrarySource(
        database: database,
        folder: music.path,
      );

      expect(await checked.scanIfChanged(), isFalse);
    });

    test('a folder that did not change is not scanned again', () async {
      // the library of setUp scanned, so it holds a fingerprint
      await database.close();

      expect(
        await library.scanIfChanged(),
        isFalse,
        reason: 'an unchanged folder must not touch the database',
      );
    });

    test('a changed folder is scanned and indexed', () async {
      final checked = LocalLibrarySource(
        database: database,
        folder: music.path,
      );
      // unchanged: the cheap root check recognises it, no rescan
      expect(await checked.scanIfChanged(), isFalse);

      // a file dropped into the folder root changes the root signature, so the
      // check falls through to the walk and the scan indexes it
      const addedPath = 'Added Track.mp3';
      File(p.join(music.path, addedPath)).writeAsBytesSync(
        File(p.join(music.path, openingPath)).readAsBytesSync(),
      );

      expect(await checked.scanIfChanged(), isTrue);

      final row = await (database.select(
        database.localSongsTable,
      )..where((t) => t.path.equals(addedPath))).getSingleOrNull();
      expect(row, isNotNull, reason: 'the added file must be indexed');
      expect(row!.state, 'indexed');
    });

    test('a scan records the fingerprint of what it indexed', () async {
      final checked = LocalLibrarySource(
        database: database,
        folder: music.path,
      );
      await checked.scan();

      await database.close();

      expect(
        await checked.scanIfChanged(),
        isFalse,
        reason: 'a full scan must leave the folder known as scanned',
      );
    });

    test('a resume landing mid-scan re-evaluates the folder after the scan settles', () async {
      // The in-flight scan lists a stale snapshot (the folder as it was
      // before the addition) while held on the gate; the resume lands while
      // that scan runs and must re-check the folder after it settles,
      // instead of assuming the scan captured the change.
      final inner = FileSystemTreeSource(music.path);
      final stale = await inner.list(); // fixture state, before the addition
      final gate = Completer<void>();
      final source = _MidScanTreeSource(inner: inner, stale: stale, gate: gate);
      final checked = LocalLibrarySource(
        database: database,
        folder: music.path,
      );
      checked.debugTreeSource = source;

      // the scan in flight: parked on the gate, its listing will be stale
      final scan = checked.scan();
      await Future<void>.delayed(Duration.zero);

      // the user drops a file into the folder while the scan runs
      const addedPath = 'Test Artist/First Album (2019)/02 - Added Track.mp3';
      File(p.join(music.path, addedPath)).writeAsBytesSync(
        File(p.join(music.path, openingPath)).readAsBytesSync(),
      );

      // the resume lands mid-scan
      final resumed = checked.scanIfChanged();
      await Future<void>.delayed(Duration.zero);

      gate.complete(); // the scan's listing returns; it indexes the stale state
      await scan;
      expect(
        await resumed,
        isTrue,
        reason: 'the resume must re-check the folder after the scan settles',
      );

      final row = await (database.select(
        database.localSongsTable,
      )..where((t) => t.path.equals(addedPath))).getSingleOrNull();
      expect(row, isNotNull, reason: 'the file added mid-scan must be indexed');
    });
  });

  group('persisted scan state', () {
    test('a restart with an unchanged root performs no walk', () async {
      // (a) the cheap decision: a fresh source instance over the same database
      // recognises the unchanged folder from the persisted root signature and
      // never lists the tree
      final counting = _CountingTreeSource(FileSystemTreeSource(music.path));
      final checked = LocalLibrarySource(
        database: database,
        folder: music.path,
      );
      checked.debugTreeSource = counting;

      expect(await checked.scanIfChanged(), isFalse);
      expect(
        counting.listCalls,
        0,
        reason: 'an unchanged root must skip the walk entirely',
      );
    });

    test('adding a file changes the persisted fingerprint and rescans', () async {
      // (b) the fingerprint is the sound change signal: a new file changes it,
      // and the next check walks and rescans
      final before = await persistedFingerprint(database, music.path);
      expect(
        before,
        isNotNull,
        reason: 'setUp scanned, so a fingerprint exists',
      );

      const addedPath = 'Added Track.mp3';
      File(p.join(music.path, addedPath)).writeAsBytesSync(
        File(p.join(music.path, openingPath)).readAsBytesSync(),
      );

      final checked = LocalLibrarySource(
        database: database,
        folder: music.path,
      );
      expect(await checked.scanIfChanged(), isTrue);

      final after = await persistedFingerprint(database, music.path);
      expect(after, isNotNull);
      expect(
        after,
        isNot(before),
        reason: 'the fingerprint must track the listing',
      );
    });

    test('an empty index still scans on first run', () async {
      // (c) no persisted state for this folder: the first check must walk and
      // scan, not decide "unchanged"
      final freshDatabase = db.Database(NativeDatabase.memory());
      addTearDown(freshDatabase.close);
      final checked = LocalLibrarySource(
        database: freshDatabase,
        folder: music.path,
      );

      expect(await checked.scanIfChanged(), isTrue);
      expect(
        checked.hasIndexedSongs,
        isTrue,
        reason: 'the first run must index the folder',
      );
    });

    test('a persisted fingerprint from another folder is ignored', () async {
      // (d) the scan state is keyed by folder: a fingerprint stored for a
      // different folder must not clear this one's check
      final other = Directory(p.join(temp.path, 'other'));
      copyDirectory(Directory(fixturePath), other);
      // scan the other folder so its fingerprint is persisted
      final otherLibrary = LocalLibrarySource(
        database: database,
        folder: other.path,
      );
      await otherLibrary.scan();
      expect(
        await persistedFingerprint(database, other.path),
        isNotNull,
        reason: 'the other folder must have its own scan state',
      );

      // a fresh source over the configured folder still walks: the other
      // folder's fingerprint is not this folder's
      final checked = LocalLibrarySource(
        database: database,
        folder: p.join(music.path, 'Test Artist'),
      );
      // this subfolder was never scanned, so its first check scans
      expect(await checked.scanIfChanged(), isTrue);
    });

    test('clear deletes the persisted scan state', () async {
      expect(
        await persistedFingerprint(database, music.path),
        isNotNull,
        reason: 'setUp scanned, so the state exists',
      );

      await library.clear();

      expect(
        await persistedFingerprint(database, music.path),
        isNull,
        reason: 'clear must delete the scan state row',
      );
      final dirs = await (database.select(
        database.localScanDirectoryTable,
      )..where((t) => t.folderKey.equals(music.path))).get();
      expect(dirs, isEmpty, reason: 'clear must delete the directory rows');
    });
  });
}

/// A [LocalTreeSource] that counts how many times [list] is walked, so a test
/// can prove the cheap unchanged check skips the walk.
class _CountingTreeSource implements LocalTreeSource {
  _CountingTreeSource(this.inner);

  final LocalTreeSource inner;
  int listCalls = 0;

  @override
  Future<List<LocalTreeEntry>> list() {
    listCalls++;
    return inner.list();
  }

  @override
  Future<List<LocalTreeEntry>> listFolderImages() => inner.listFolderImages();

  @override
  Future<File> materialize(LocalTreeEntry entry) => inner.materialize(entry);
}

/// A [LocalTreeSource] whose first listing is held on [gate] and then returns
/// the pre-captured [stale] snapshot; later listings delegate to [inner].
/// Models a scan that listed the folder before a change arrived.
class _MidScanTreeSource implements LocalTreeSource {
  _MidScanTreeSource({
    required this.inner,
    required this.stale,
    required this.gate,
  });

  final LocalTreeSource inner;
  final List<LocalTreeEntry> stale;
  final Completer<void> gate;
  var first = true;

  @override
  Future<List<LocalTreeEntry>> list() async {
    if (!first) return inner.list();
    first = false;
    await gate.future;
    return stale;
  }

  @override
  Future<List<LocalTreeEntry>> listFolderImages() => inner.listFolderImages();

  @override
  Future<File> materialize(LocalTreeEntry entry) => inner.materialize(entry);
}
