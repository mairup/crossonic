/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

/// The folder validation the sync settings rely on: a path is accepted only
/// when the app can actually create and write it, and the message names what
/// is wrong. The move is what keeps an existing library usable when the folder
/// changes.
void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('sync-folder-test');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  group('validateSyncFolder', () {
    test('an empty path is rejected', () async {
      final result = await validateSyncFolder('   ');

      expect(result, isA<Err>());
      expect((result as Err).error.toString(), contains('Enter a folder path'));
    });

    test('a relative path is rejected', () async {
      final result = await validateSyncFolder('music/sync');

      expect(result, isA<Err>());
      expect((result as Err).error.toString(), contains('not a full path'));
    });

    test('a missing folder is created and accepted', () async {
      final target = path.join(temp.path, 'nested', 'synced songs');

      final result = await validateSyncFolder(target);

      expect(result, isA<Ok<String>>());
      expect((result as Ok<String>).value, target);
      expect(Directory(target).existsSync(), isTrue);
    });

    test('a path that is a file is rejected', () async {
      final file = File(path.join(temp.path, 'notes.txt'));
      await file.writeAsString('x');

      final result = await validateSyncFolder(file.path);

      expect(result, isA<Err>());
      expect((result as Err).error.toString(), contains('not a folder'));
    });

    test('a folder that cannot be written is rejected', () async {
      final target = Directory(path.join(temp.path, 'read-only'));
      await target.create();
      // Directory has no setMode: chmod is the way to take write away
      await Process.run('chmod', ['500', target.path]);

      final result = await validateSyncFolder(target.path);

      expect(result, isA<Err>());
      expect((result as Err).error.toString(), contains('Cannot write'));
    });

    test('the write probe does not stay in the folder', () async {
      final target = path.join(temp.path, 'clean');

      await validateSyncFolder(target);

      expect(
        await Directory(target).list().toList(),
        isEmpty,
        reason: 'the probe is created and deleted, so nothing is left behind',
      );
    });

    test('a folder inside the Android base is accepted', () async {
      final base = path.join(temp.path, 'app-files');
      await Directory(base).create();

      final result = await validateSyncFolder(
        path.join(base, 'synced'),
        androidBase: base,
      );

      expect(result, isA<Ok<String>>());
    });

    test('the Android base itself is accepted', () async {
      final base = path.join(temp.path, 'app-files');
      await Directory(base).create();

      final result = await validateSyncFolder(base, androidBase: base);

      expect(result, isA<Ok<String>>());
    });

    test('a folder outside the Android base is rejected', () async {
      final base = path.join(temp.path, 'app-files');
      await Directory(base).create();

      final result = await validateSyncFolder(
        path.join(temp.path, 'shared'),
        androidBase: base,
      );

      expect(result, isA<Err>());
      expect((result as Err).error.toString(), contains(base));
    });
  });

  group('moveSyncLibraryFiles', () {
    test('files move by name, a subdirectory stays', () async {
      final from = Directory(path.join(temp.path, 'old'));
      final to = Directory(path.join(temp.path, 'new'));
      await from.create();
      await to.create();
      await File(path.join(from.path, 'song1')).writeAsString('bytes1');
      await File(path.join(from.path, 'song2')).writeAsString('bytes2');
      final sub = Directory(path.join(from.path, 'kept'));
      await sub.create();
      await File(path.join(sub.path, 'file')).writeAsString('x');

      final counts = await moveSyncLibraryFiles(from.path, to.path, {
        'song1',
        'song2',
      });

      expect(counts.moved, 2);
      expect(counts.failed, 0);
      expect(File(path.join(to.path, 'song1')).readAsStringSync(), 'bytes1');
      expect(File(path.join(to.path, 'song2')).readAsStringSync(), 'bytes2');
      expect(File(path.join(from.path, 'song1')).existsSync(), isFalse);
      expect(
        Directory(path.join(from.path, 'kept')).existsSync(),
        isTrue,
        reason:
            'the app writes files, not directories, so it does not move them',
      );
    });

    test('a file the app did not write stays where it is', () async {
      final from = Directory(path.join(temp.path, 'old'))..createSync();
      final to = Directory(path.join(temp.path, 'new'))..createSync();
      await File(path.join(from.path, 'song1')).writeAsString('bytes1');
      final mine = File(path.join(from.path, 'My own track.mp3'))
        ..writeAsString('mine');

      final counts = await moveSyncLibraryFiles(from.path, to.path, {'song1'});

      expect(counts.moved, 1);
      expect(counts.failed, 0);
      expect(File(path.join(to.path, 'song1')).existsSync(), isTrue);
      expect(
        mine.existsSync(),
        isTrue,
        reason:
            'the folder may be one the user already kept other files in, '
            'and a file the app did not write is none of its business',
      );
      expect(
        File(path.join(to.path, 'My own track.mp3')).existsSync(),
        isFalse,
      );
    });

    test('the same folder moves nothing', () async {
      final dir = Directory(path.join(temp.path, 'same'));
      await dir.create();
      await File(path.join(dir.path, 'song1')).writeAsString('x');

      final counts = await moveSyncLibraryFiles(dir.path, dir.path, {'song1'});

      expect(counts.moved, 0);
      expect(File(path.join(dir.path, 'song1')).existsSync(), isTrue);
    });

    test('a folder that is gone moves nothing', () async {
      final to = Directory(path.join(temp.path, 'new'));
      await to.create();

      final counts = await moveSyncLibraryFiles(
        path.join(temp.path, 'never-existed'),
        to.path,
        {'song1'},
      );

      expect(counts.moved, 0);
      expect(counts.failed, 0);
    });

    test(
      'moves percent-encoded scoped flat files for owned song ids',
      () async {
        final from = Directory(path.join(temp.path, 'old'))..createSync();
        final to = Directory(path.join(temp.path, 'new'))..createSync();
        final ownedFlat = safeFlatFilename('srvA:song1');
        final unownedFlat = safeFlatFilename('srvA:other');
        await File(path.join(from.path, ownedFlat)).writeAsString('scoped');
        await File(path.join(from.path, unownedFlat)).writeAsString('stay');

        final counts = await moveSyncLibraryFiles(from.path, to.path, {
          'srvA:song1',
        });

        expect(counts.moved, 1);
        expect(counts.failed, 0);
        expect(
          File(path.join(to.path, ownedFlat)).readAsStringSync(),
          'scoped',
        );
        expect(File(path.join(from.path, ownedFlat)).existsSync(), isFalse);
        expect(File(path.join(from.path, unownedFlat)).existsSync(), isTrue);
        expect(File(path.join(to.path, unownedFlat)).existsSync(), isFalse);
      },
    );
  });

  group('sync folder helpers', () {
    test('recognizes Android SAF tree URIs and iOS bookmark URIs', () {
      expect(
        isSafTreeUri(
          'content://com.android.externalstorage.documents/tree/primary%3AMusic',
        ),
        isTrue,
      );
      expect(isSafTreeUri('/home/mai/Music'), isFalse);

      expect(isBookmarkUri('urlbookmark://abc123'), isTrue);
      expect(isBookmarkUri('/home/mai/Music'), isFalse);
    });

    test('formats default, desktop, and Android SAF folder labels', () {
      expect(
        formatSyncFolderDisplay('/app/downloaded_songs', isDefault: true),
        'Default',
      );
      expect(formatSyncFolderDisplay(null, isDefault: false), 'Default');
      expect(
        formatSyncFolderDisplay('/home/mai/Music/crossonic', isDefault: false),
        '/home/mai/Music/crossonic',
      );
      expect(
        formatSyncFolderDisplay(
          'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic',
          isDefault: false,
        ),
        'Internal storage/Music/Crossonic',
      );
      expect(
        formatSyncFolderDisplay(
          'content://com.android.externalstorage.documents/tree/primary%3A',
          isDefault: false,
        ),
        'Internal storage',
      );
      expect(
        formatSyncFolderDisplay(
          'content://com.android.externalstorage.documents/tree/home%3ACrossonic',
          isDefault: false,
        ),
        'Documents/Crossonic',
      );
      expect(
        formatSyncFolderDisplay(
          'content://com.android.externalstorage.documents/tree/1234-5678%3AMusic',
          isDefault: false,
        ),
        '1234-5678/Music',
      );
      expect(
        formatSyncFolderDisplay(
          'content://com.example.provider/tree/custom_root',
          isDefault: false,
        ),
        'custom_root',
      );
    });
  });
}
