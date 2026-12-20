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
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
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
    test('the first check scans', () async {
      final checked = LocalLibrarySource(database: database, folder: music.path);

      expect(await checked.scanIfChanged(), isTrue);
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
      final checked = LocalLibrarySource(database: database, folder: music.path);
      expect(await checked.scanIfChanged(), isTrue);

      const addedPath = 'Test Artist/First Album (2019)/02 - Added Track.mp3';
      File(
        p.join(music.path, addedPath),
      ).writeAsBytesSync(File(p.join(music.path, openingPath)).readAsBytesSync());

      expect(await checked.scanIfChanged(), isTrue);

      final row = await (database.select(
        database.localSongsTable,
      )..where((t) => t.path.equals(addedPath))).getSingleOrNull();
      expect(row, isNotNull, reason: 'the added file must be indexed');
      expect(row!.state, 'indexed');
    });

    test('a scan records the fingerprint of what it indexed', () async {
      final checked = LocalLibrarySource(database: database, folder: music.path);
      await checked.scan();

      await database.close();

      expect(
        await checked.scanIfChanged(),
        isFalse,
        reason: 'a full scan must leave the folder known as scanned',
      );
    });

    test(
      'switching folders while a scan is in flight indexes the new folder',
      () async {
        final gate = Completer<void>();
        final dirB = Directory(p.join(temp.path, 'folder_b'))..createSync();
        File(
          p.join(dirB.path, 'track_b.mp3'),
        ).writeAsBytesSync(File(p.join(music.path, openingPath)).readAsBytesSync());

        final slowSaf = _GatedSafClient(
          gate: gate,
          entryBytes: File(p.join(music.path, openingPath)).readAsBytesSync(),
        );
        final switching = LocalLibrarySource(
          database: database,
          folder: 'content://tree/a',
          saf: slowSaf,
        );

        final firstScan = switching.scan();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Switch to folder B while folder A's scan is still blocked in listTree.
        final switchResult = switching.setFolder(dirB.path);
        gate.complete();
        await firstScan;
        await switchResult;

        final rows = await database.select(database.localSongsTable).get();
        expect(rows.map((r) => r.path), ['track_b.mp3']);
        expect(switching.folder, dirB.path);
      },
    );
  });
}

class _GatedSafClient implements SyncFolderSafClient {
  final Completer<void> gate;
  final List<int> entryBytes;

  _GatedSafClient({required this.gate, required this.entryBytes});

  @override
  Future<String?> pickDirectory({String? initialUri}) async => null;

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async {
    await gate.future;
    return [
      SafTreeEntry(
        relativePath: 'track_a.mp3',
        documentUri: 'content://tree/a/doc/1',
        lastModified: DateTime.utc(2024, 1, 1),
        size: entryBytes.length,
      ),
    ];
  }

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async {
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(entryBytes);
  }
}
