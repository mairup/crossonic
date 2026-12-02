/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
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
    await database.close();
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
}
