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
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as path;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockKeyValueRepository extends Mock implements KeyValueRepository {}

class FakeSyncFolderSafClient implements SyncFolderSafClient {
  final Set<String> validTrees = {};
  final Set<String> directories = {};
  final Map<String, Map<String, String>> trees = {};
  final Map<String, List<int>> docBytes = {};
  Future<String?> Function({String? initialUri})? onPickDirectory;
  int _nextId = 1;

  void addTree(String treeUri, {Map<String, List<int>> files = const {}}) {
    validTrees.add(treeUri);
    trees[treeUri] = {};
    for (final entry in files.entries) {
      final docUri = _docUri(treeUri, entry.key);
      trees[treeUri]![entry.key] = docUri;
      docBytes[docUri] = entry.value;
    }
  }

  String _docUri(String treeUri, String name) =>
      '$treeUri/document/${_nextId++}_${Uri.encodeComponent(name)}';

  @override
  Future<String?> pickDirectory({String? initialUri}) async {
    if (onPickDirectory != null) {
      return onPickDirectory!(initialUri: initialUri);
    }
    return null;
  }

  @override
  Future<Result<void>> validateTreeUri(String treeUri) async {
    if (validTrees.contains(treeUri)) {
      return const Result.ok(null);
    }
    return const Result.error(
      AppException('Selected folder is not accessible'),
    );
  }

  @override
  Future<Map<String, String>> listChildren(String treeUri) async {
    _requireTree(treeUri);
    return {
      for (final entry in trees[treeUri]!.entries)
        if (!entry.key.contains('/')) entry.key: entry.value,
    };
  }

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async {
    _requireTree(treeUri);
    return trees[treeUri]!.entries
        .map(
          (entry) => SafTreeEntry(
            relativePath: entry.key,
            documentUri: entry.value,
            lastModified: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
            size: docBytes[entry.value]?.length ?? 0,
          ),
        )
        .toList();
  }

  @override
  Future<bool> deleteDocument(String documentUri) async {
    docBytes.remove(documentUri);
    for (final tree in trees.values) {
      tree.removeWhere((_, uri) => uri == documentUri);
    }
    return true;
  }

  @override
  Future<String> copyFileToTree({
    required String sourcePath,
    required String treeUri,
    required String displayName,
    String? existingDocUri,
  }) async {
    _requireTree(_rootOf(treeUri));
    final bytes = File(sourcePath).readAsBytesSync();
    return _store(treeUri, displayName, bytes, existingDocUri);
  }

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async {
    final bytes = docBytes[sourceDocUri];
    if (bytes == null) {
      throw const AppException('Source SAF document missing');
    }
    final file = File(destPath);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes);
  }

  @override
  Future<String> copyDocumentToTree({
    required String sourceDocUri,
    required String destTreeUri,
    required String displayName,
    String? existingDocUri,
  }) async {
    _requireTree(_rootOf(destTreeUri));
    final bytes = docBytes[sourceDocUri];
    if (bytes == null) {
      throw const AppException('Copy between SAF trees failed');
    }
    return _store(
      destTreeUri,
      displayName,
      List<int>.from(bytes),
      existingDocUri,
    );
  }

  @override
  Future<String> ensureDirectory({
    required String treeUri,
    required String relativePath,
  }) async {
    _requireTree(treeUri);
    directories.add(relativePath);
    return '$treeUri/dir/${Uri.encodeComponent(relativePath)}';
  }

  void _requireTree(String treeUri) {
    if (!validTrees.contains(treeUri)) {
      throw const AppException('Selected folder is not accessible');
    }
  }

  String _store(
    String treeUri,
    String displayName,
    List<int> bytes,
    String? existingDocUri,
  ) {
    final directory = _directoryOf(treeUri);
    final relativePath = directory.isEmpty
        ? displayName
        : '$directory/$displayName';
    final tree = trees[_rootOf(treeUri)]!;
    if (existingDocUri != null && docBytes.containsKey(existingDocUri)) {
      tree.removeWhere((_, uri) => uri == existingDocUri);
      docBytes[existingDocUri] = bytes;
      tree[relativePath] = existingDocUri;
      return existingDocUri;
    }
    final uri = _docUri(treeUri, relativePath);
    tree[relativePath] = uri;
    docBytes[uri] = bytes;
    return uri;
  }

  /// The tree root of [treeUri], which may be a directory token
  /// `ensureDirectory` returned rather than the tree itself.
  String _rootOf(String treeUri) {
    const marker = '/dir/';
    final index = treeUri.indexOf(marker);
    if (index < 0) return treeUri;
    return treeUri.substring(0, index);
  }

  String _directoryOf(String treeUri) {
    const marker = '/dir/';
    final index = treeUri.indexOf(marker);
    if (index < 0) return '';
    return Uri.decodeComponent(treeUri.substring(index + marker.length));
  }
}

/// The folder setting: what a stored path resolves to at startup, what a
/// change moves and stores, and what the tasks are built to write to. The
/// plugin seams are injected so the settings behaviour runs without the
/// download plugin, which a test run does not load.
void main() {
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
  late Directory temp;
  late String appDir;

  var cancelled = 0;
  var syncPasses = 0;

  setUp(() async {
    cancelled = 0;
    syncPasses = 0;
    database = db.Database(NativeDatabase.memory());
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    keyValue = KeyValueRepository(database: database);
    favorites = MockFavoritesRepository();
    temp = await Directory.systemTemp.createTemp('sync-folder-downloader');
    appDir = path.join(temp.path, 'app-support', 'downloaded_songs');
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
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
    await temp.delete(recursive: true);
  });

  /// The folder the downloader under test is writing to, read through its
  /// public getter so the task-location seam follows a folder change.
  String Function() downloaderFolder = () => appDir;

  /// A downloader whose plugin calls are recorded. [enqueued] collects the
  /// tasks the sync builds, which is where the folder a task writes to shows.
  ///
  /// The task location is the plugin's own Linux rule: the app's own folder is
  /// `applicationSupport` + `downloaded_songs`, and any folder the user picked
  /// is the absolute path without its leading separator, resolved from the
  /// system root. The plugin is not loaded in a test run, so the rule is
  /// spelled out here and the task is checked against it.
  SongDownloader makeDownloader({
    String? androidBasePath,
    List<DownloadTask>? enqueued,
    KeyValueRepository? keyValueOverride,
    void Function()? onCancel,
    SyncFolderSafClient? saf,
    Future<String?> Function({String? initialSafUri})? pickDirectory,
  }) {
    final downloader = SongDownloader(
      db: database,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: repo,
      keyValue: keyValueOverride ?? keyValue,
      favorites: favorites,
      defaultDir: () async => appDir,
      androidBase: () async => androidBasePath,
      cancelGroup: () async {
        cancelled++;
        onCancel?.call();
      },
      syncPass: () {
        syncPasses++;
      },
      taskLocation: () async {
        final dir = downloaderFolder();
        if (dir == appDir) {
          return (
            base: BaseDirectory.applicationSupport,
            directory: "downloaded_songs",
          );
        }
        return (base: BaseDirectory.root, directory: dir.substring(1));
      },
      enqueue: enqueued == null
          ? (task) async => true
          : (task) async {
              enqueued.add(task);
              return true;
            },
      saf: saf,
      tempDirectory: () async => temp,
      pickDirectory: pickDirectory,
    );
    // the seam reads the instance it belongs to, so a folder change is seen
    downloaderFolder = () => downloader.syncFolder ?? appDir;
    return downloader;
  }

  /// A song the sync can resolve a format for from its cached row, so the
  /// task is built without asking the mock server.
  Future<void> addSong(String id) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: "",
      title: id,
      displayArtist: "",
      contentType: const Value("audio/mpeg"),
      bitRate: const Value(192),
      updated: DateTime.now(),
    ),
  );

  Song song(String id) => Song(
    id: id,
    coverId: '',
    title: id,
    displayArtist: '',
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
    contentType: 'audio/mpeg',
    sampleRate: null,
    bitDepth: null,
    bitRate: 192,
    size: null,
    suffix: null,
  );

  group('startup folder', () {
    test("the app's own folder is used when nothing is stored", () async {
      final downloader = makeDownloader();

      await downloader.resolveSyncFolder();

      expect(downloader.syncFolder, appDir);
      expect(downloader.syncFolderIsDefault, isTrue);
    });

    test('the stored folder is used at startup', () async {
      final folder = path.join(temp.path, 'music-sync');
      await keyValue.store(SongDownloader.syncFolderKey, folder);

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();

      expect(downloader.syncFolder, folder);
      expect(downloader.syncFolderIsDefault, isFalse);
    });

    test("an unusable stored folder falls back to the app's own folder, "
        "and the setting is kept", () async {
      final file = File(path.join(temp.path, 'not-a-folder'));
      await file.writeAsString('x');
      await keyValue.store(SongDownloader.syncFolderKey, file.path);

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();

      expect(downloader.syncFolder, appDir);
      expect(downloader.syncFolderIsDefault, isTrue);
      expect(
        await keyValue.loadString(SongDownloader.syncFolderKey),
        file.path,
        reason:
            'the setting is not deleted because the folder is missing today',
      );
    });

    test('a stored folder outside the Android base falls back', () async {
      final base = path.join(temp.path, 'app-files');
      await Directory(base).create();
      await keyValue.store(
        SongDownloader.syncFolderKey,
        path.join(temp.path, 'shared'),
      );

      final downloader = makeDownloader(androidBasePath: base);
      await downloader.resolveSyncFolder();

      expect(downloader.syncFolder, appDir);
      expect(downloader.syncFolderIsDefault, isTrue);
    });

    test('the setting survives a restart', () async {
      final folder = path.join(temp.path, 'music-sync');
      final first = makeDownloader();
      await first.resolveSyncFolder();
      await first.setSyncFolder(folder);

      // the same database, a new downloader: the way the app comes back
      final restarted = makeDownloader();
      await restarted.resolveSyncFolder();

      expect(restarted.syncFolder, folder);
      expect(restarted.syncFolderIsDefault, isFalse);
    });
  });

  group('setSyncFolder', () {
    test('a missing folder is created, stored, and used', () async {
      final folder = path.join(temp.path, 'new', 'synced songs');
      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();

      final result = await downloader.setSyncFolder(folder);

      expect(result, isA<Ok>());
      expect(Directory(folder).existsSync(), isTrue);
      expect(downloader.syncFolder, folder);
      expect(downloader.syncFolderIsDefault, isFalse);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), folder);
    });

    test('the files already synced move with their names', () async {
      final old = Directory(appDir);
      await old.create(recursive: true);
      await File(path.join(old.path, 'song1')).writeAsString('bytes1');
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'song1', added: DateTime.now()),
      );
      final folder = path.join(temp.path, 'moved');

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      await downloader.setSyncFolder(folder);

      expect(File(path.join(folder, 'song1')).readAsStringSync(), 'bytes1');
      expect(File(path.join(old.path, 'song1')).existsSync(), isFalse);
      expect(
        cancelled,
        1,
        reason: 'in-flight transfers must not land in the old folder',
      );
      expect(syncPasses, 1, reason: 'the sync re-scans the new folder');
    });

    test('a file the app did not write stays in the old folder', () async {
      final old = Directory(appDir);
      await old.create(recursive: true);
      await File(path.join(old.path, 'song1')).writeAsString('bytes1');
      final mine = File(path.join(old.path, 'My own track.mp3'))
        ..writeAsString('mine');
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'song1', added: DateTime.now()),
      );
      final folder = path.join(temp.path, 'moved');

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      final result = await downloader.setSyncFolder(folder);

      expect(result, isA<Ok>());
      expect(File(path.join(folder, 'song1')).existsSync(), isTrue);
      expect(
        mine.existsSync(),
        isTrue,
        reason: 'a folder the user picked may already hold their own files',
      );
      expect(File(path.join(folder, 'My own track.mp3')).existsSync(), isFalse);
    });

    test('a transfer that lands as the change runs is still moved', () async {
      final old = Directory(path.join(temp.path, 'curving'))..createSync();
      await File(path.join(old.path, 'song1')).writeAsString('bytes1');
      final next = path.join(temp.path, 'next');
      void Function()? lateLanding;
      final downloader = makeDownloader(onCancel: () => lateLanding?.call());
      await downloader.resolveSyncFolder();
      await downloader.setSyncFolder(old.path);
      // song2 is a library song whose transfer completes exactly when the
      // change cancels the transfers in flight
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'song2', added: DateTime.now()),
      );
      final landing = File(path.join(old.path, 'song2'));
      lateLanding = () => landing.writeAsStringSync('late');

      await downloader.setSyncFolder(next);

      expect(
        File(path.join(next, 'song2')).readAsStringSync(),
        'late',
        reason:
            'the cancel runs before the move, so a file that lands then is '
            'still in the folder the move walks',
      );
      expect(landing.existsSync(), isFalse);
    });

    test('a setting that cannot be stored moves nothing', () async {
      final old = Directory(appDir);
      await old.create(recursive: true);
      await File(path.join(old.path, 'song1')).writeAsString('bytes1');
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'song1', added: DateTime.now()),
      );
      final broken = MockKeyValueRepository();
      when(() => broken.loadString(any())).thenAnswer((_) async => null);
      when(() => broken.store<String>(any(), any()))
          .thenThrow(const FileSystemException('disk full'));

      final downloader = makeDownloader(keyValueOverride: broken);
      await downloader.resolveSyncFolder();
      final result = await downloader.setSyncFolder(
        path.join(temp.path, 'moved'),
      );

      expect(result, isA<Err>());
      expect(File(path.join(old.path, 'song1')).existsSync(), isTrue);
      expect(downloader.syncFolder, appDir);
      expect(cancelled, 0);
      expect(syncPasses, 0);
    });

    test('a relative path is refused and nothing moves', () async {
      final old = Directory(appDir);
      await old.create(recursive: true);
      await File(path.join(old.path, 'song1')).writeAsString('bytes1');

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      final result = await downloader.setSyncFolder('music/sync');

      expect(result, isA<Err>());
      expect(downloader.syncFolder, appDir);
      expect(File(path.join(old.path, 'song1')).existsSync(), isTrue);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
      expect(cancelled, 0);
      expect(syncPasses, 0);
    });

    test('a folder outside the Android base is refused', () async {
      final base = path.join(temp.path, 'app-files');
      await Directory(base).create();

      final downloader = makeDownloader(androidBasePath: base);
      await downloader.resolveSyncFolder();
      final result = await downloader.setSyncFolder(
        path.join(temp.path, 'shared'),
      );

      expect(result, isA<Err>());
      expect((result as Err).error.toString(), contains(base));
      expect(downloader.syncFolder, appDir);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
    });

    test("asking for the app's own folder clears the setting", () async {
      final folder = path.join(temp.path, 'music-sync');
      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      await downloader.setSyncFolder(folder);

      final result = await downloader.setSyncFolder(appDir);

      expect(result, isA<Ok>());
      expect(downloader.syncFolderIsDefault, isTrue);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
    });

    test('resetSyncFolder moves the files back', () async {
      final folder = Directory(path.join(temp.path, 'music-sync'));
      await folder.create();
      await File(path.join(folder.path, 'song1')).writeAsString('bytes1');
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'song1', added: DateTime.now()),
      );
      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      await keyValue.store(SongDownloader.syncFolderKey, folder.path);
      await downloader.resolveSyncFolder();

      final result = await downloader.resetSyncFolder();

      expect(result, isA<Ok>());
      expect(File(path.join(appDir, 'song1')).readAsStringSync(), 'bytes1');
      expect(downloader.syncFolderIsDefault, isTrue);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
    });

    test("the Android base check does not refuse the app's own folder", () async {
      // the app's own folder is the internal support dir, which is outside the
      // tree scoped storage lets the app write to: a reset must still land
      final base = Directory(path.join(temp.path, 'app-files'))..createSync();
      final folder = Directory(path.join(base.path, 'synced'))..createSync();
      await File(path.join(folder.path, 'song1')).writeAsString('bytes1');
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'song1', added: DateTime.now()),
      );
      final downloader = makeDownloader(androidBasePath: base.path);
      await downloader.resolveSyncFolder();
      await downloader.setSyncFolder(folder.path);

      final result = await downloader.resetSyncFolder();

      expect(result, isA<Ok>());
      expect(downloader.syncFolder, appDir);
      expect(downloader.syncFolderIsDefault, isTrue);
      expect(File(path.join(appDir, 'song1')).readAsStringSync(), 'bytes1');
    });

    test("typing the app's own folder on Android resets the setting", () async {
      final base = Directory(path.join(temp.path, 'app-files'))..createSync();
      final downloader = makeDownloader(androidBasePath: base.path);
      await downloader.resolveSyncFolder();
      await downloader.setSyncFolder(path.join(base.path, 'synced'));

      final result = await downloader.setSyncFolder(appDir);

      expect(result, isA<Ok>());
      expect(downloader.syncFolder, appDir);
      expect(downloader.syncFolderIsDefault, isTrue);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
    });

    test('the folder change notifies listeners', () async {
      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      var changes = 0;
      downloader.addListener(() => changes++);

      await downloader.setSyncFolder(path.join(temp.path, 'music-sync'));

      expect(changes, 1);
    });

    test(
      'asking for the folder the app already uses changes nothing',
      () async {
        final folder = path.join(temp.path, 'music-sync');
        final downloader = makeDownloader();
        await downloader.resolveSyncFolder();
        await downloader.setSyncFolder(folder);
        cancelled = 0;
        syncPasses = 0;

        final result = await downloader.setSyncFolder(folder);

        expect(result, isA<Ok>());
        expect(cancelled, 0);
        expect(syncPasses, 0);
      },
    );
  });

  group('tasks follow the folder', () {
    test('a custom folder is the directory the task writes to', () async {
      final folder = path.join(temp.path, 'music-sync');
      await addSong('mp31');
      final tasks = <DownloadTask>[];
      final downloader = makeDownloader(enqueued: tasks);
      await downloader.resolveSyncFolder();
      await downloader.setSyncFolder(folder);

      await downloader.toggleDownload(song('mp31'));

      expect(tasks.single.baseDirectory, BaseDirectory.root);
      // the task stores the directory without its leading separator: the
      // plugin joins it to the system root, which resolves to the same path
      expect(tasks.single.directory, folder.substring(1));
      expect(tasks.single.filename, 'mp31');
    });

    test("the default location keeps the app's own folder", () async {
      await addSong('mp31');
      final tasks = <DownloadTask>[];
      final downloader = makeDownloader(enqueued: tasks);

      await downloader.toggleDownload(song('mp31'));

      expect(tasks.single.baseDirectory, BaseDirectory.applicationSupport);
      expect(tasks.single.directory, "downloaded_songs");
    });
  });

  group('Android SAF folder', () {
    const safTreeA =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic';
    const safTreeB =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FOther';

    test('resolveSyncFolder accepts valid SAF tree URI and falls back when invalid', () async {
      final saf = FakeSyncFolderSafClient()..addTree(safTreeA);
      await keyValue.store(SongDownloader.syncFolderKey, safTreeA);

      final valid = makeDownloader(saf: saf);
      await valid.resolveSyncFolder();

      expect(valid.syncFolder, safTreeA);
      expect(valid.syncFolderIsDefault, isFalse);
      expect(valid.syncFolderDisplay, 'Internal storage/Music/Crossonic');

      await keyValue.store(SongDownloader.syncFolderKey, safTreeB);
      final invalid = makeDownloader(saf: saf);
      await invalid.resolveSyncFolder();

      expect(invalid.syncFolder, appDir);
      expect(invalid.syncFolderIsDefault, isTrue);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), safTreeB);
    });

    test('moves owned files default -> SAF -> SAF -> default without touching user files', () async {
      final saf = FakeSyncFolderSafClient()
        ..addTree(safTreeA, files: {'user.mp3': 'keep'.codeUnits})
        ..addTree(safTreeB);

      final old = Directory(appDir)..createSync(recursive: true);
      await File(path.join(old.path, 'song1')).writeAsString('bytes1');
      await File(path.join(old.path, 'user_local.mp3')).writeAsString('mine');
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'song1', added: DateTime.now()),
      );

      final downloader = makeDownloader(saf: saf);
      await downloader.resolveSyncFolder();

      expect(await downloader.setSyncFolder(safTreeA), isA<Ok>());
      expect(File(path.join(old.path, 'song1')).existsSync(), isFalse);
      expect(File(path.join(old.path, 'user_local.mp3')).existsSync(), isTrue);
      expect(saf.trees[safTreeA]!.keys, containsAll(['song1', 'user.mp3']));

      // Move SAF -> SAF
      expect(await downloader.setSyncFolder(safTreeB), isA<Ok>());
      expect(saf.trees[safTreeA]!.keys, equals(['user.mp3']));
      expect(saf.trees[safTreeB]!.keys, equals(['song1']));

      // Reset SAF -> default
      expect(await downloader.resetSyncFolder(), isA<Ok>());
      expect(downloader.syncFolderIsDefault, isTrue);
      expect(saf.trees[safTreeB], isEmpty);
      expect(File(path.join(appDir, 'song1')).readAsStringSync(), 'bytes1');
    });

    test('SAF downloads build UriDownloadTask and resolve content URI playback path', () async {
      final saf = FakeSyncFolderSafClient()..addTree(safTreeA);
      await addSong('mp31');
      final tasks = <DownloadTask>[];
      final downloader = makeDownloader(saf: saf, enqueued: tasks);
      await downloader.resolveSyncFolder();
      await downloader.setSyncFolder(safTreeA);

      await downloader.toggleDownload(song('mp31'));

      expect(tasks.single, isA<UriDownloadTask>());
      final uriTask = tasks.single as UriDownloadTask;
      expect(uriTask.directoryUri, Uri.parse(safTreeA));
      expect(uriTask.filename, 'mp31');

      const docUri = '$safTreeA/document/primary%3AMusic%2FCrossonic%2Fmp31';
      final completedTask = UriDownloadTask.fromJson({
        ...uriTask.toJson(),
        'filename': ':::mp31::::::$docUri:::',
      });
      downloader.taskStatusUpdate(
        TaskStatusUpdate(completedTask, TaskStatus.complete),
      );

      expect(downloader.isDownloaded('mp31'), isTrue);
      expect(downloader.getPath('mp31'), docUri);
    });

    test('moves native layout files to SAF, keeps the rows, and resolves SAF URIs', () async {
      const songId = 'srvA:song1';
      final saf = FakeSyncFolderSafClient()..addTree(safTreeA);
      final old = Directory(appDir)..createSync(recursive: true);

      const layoutRel = 'Artist/Album (2024)/01 - Track.mp3';
      final layoutFile = File(
        path.join(old.path, 'Artist', 'Album (2024)', '01 - Track.mp3'),
      );
      layoutFile.parent.createSync(recursive: true);
      await layoutFile.writeAsString('layout-bytes');
      await File(path.join(old.path, safeFlatFilename(songId)))
          .writeAsString('stale-flat');

      await database.managers.songDownloadTable.create(
        (o) => o(songId: songId, added: DateTime.now()),
      );
      await database
          .into(database.localSongsTable)
          .insert(
            db.LocalSongsTableCompanion.insert(
              uuid: 'uuid-layout-1',
              path: layoutRel,
              serverSongId: const Value(songId),
              lastModified: DateTime.now(),
              scannedAt: DateTime.now(),
            ),
          );

      final downloader = makeDownloader(saf: saf);
      await downloader.resolveSyncFolder();

      final result = await downloader.setSyncFolder(safTreeA);

      expect(result, isA<Ok>());
      expect(layoutFile.existsSync(), isFalse);
      // the startup reconcile marks the moved files downloaded, exactly as it
      // does for a library the app opens on
      await downloader.reconcileSyncFolder({songId});
      // the layout path is kept: the row is the sync's record of the file, and
      // the SAF tree holds the same structure as a native folder
      expect(saf.trees[safTreeA]!.keys, contains(layoutRel));
      final expectedUri = saf.trees[safTreeA]![layoutRel];
      expect(expectedUri, isNotNull);
      expect(String.fromCharCodes(saf.docBytes[expectedUri]!), 'layout-bytes');
      expect(downloader.getPath(songId), expectedUri);

      final rows = await database.select(database.localSongsTable).get();
      expect(rows, hasLength(1));
      expect(rows.single.path, layoutRel);
      expect(rows.single.contentUri, expectedUri);
    });
  });

  group('pickSyncFolder', () {
    test(
      'canceled picker returns Ok(false) and leaves settings unchanged',
      () async {
        final downloader = makeDownloader(
          pickDirectory: ({initialSafUri}) async => null,
        );
        await downloader.resolveSyncFolder();

        final result = await downloader.pickSyncFolder();

        expect(result, isA<Ok<bool>>());
        expect((result as Ok<bool>).value, isFalse);
        expect(downloader.syncFolderIsDefault, isTrue);
      },
    );

    test('picked folder applies and returns Ok(true)', () async {
      final picked = path.join(temp.path, 'picked-music');
      final downloader = makeDownloader(
        pickDirectory: ({initialSafUri}) async => picked,
      );
      await downloader.resolveSyncFolder();

      final result = await downloader.pickSyncFolder();

      expect(result, isA<Ok<bool>>());
      expect((result as Ok<bool>).value, isTrue);
      expect(downloader.syncFolder, picked);
      expect(downloader.syncFolderIsDefault, isFalse);
    });

    test('picker exception returns Err', () async {
      final downloader = makeDownloader(
        pickDirectory: ({initialSafUri}) async =>
            throw const AppException('Permission denied'),
      );
      await downloader.resolveSyncFolder();

      final result = await downloader.pickSyncFolder();

      expect(result, isA<Err<bool>>());
    });
  });

  group('resetSyncSettings', () {
    test('resets favorites, quality, and folder while pruning favorite-only files and preserving kept + user files', () async {
      when(() => repo.getStarredSongs())
          .thenAnswer((_) async => const Result.ok(<Song>[]));

      final customDir = Directory(path.join(temp.path, 'custom-music'))
        ..createSync();
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'keep1', added: DateTime.now()),
      );
      await database.managers.favoritesTable.create(
        (o) => o(
          id: 'fav1',
          type: FavoriteType.song.name,
          starred: DateTime.now(),
        ),
      );

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      await downloader.setSyncQuality(SyncQuality.best);
      await downloader.setFavoritesDownload(true);
      await downloader.setSyncFolder(customDir.path);

      // Simulate synced files + a user-owned file in the custom folder
      await File(path.join(customDir.path, 'keep1')).writeAsString('keep');
      await File(path.join(customDir.path, 'fav1')).writeAsString('fav');
      await File(path.join(customDir.path, 'My own track.mp3'))
          .writeAsString('mine');
      downloader.taskStatusUpdate(
        TaskStatusUpdate(
          DownloadTask(url: 'http://music.example/keep1', taskId: 'keep1'),
          TaskStatus.complete,
        ),
      );
      downloader.taskStatusUpdate(
        TaskStatusUpdate(
          DownloadTask(url: 'http://music.example/fav1', taskId: 'fav1'),
          TaskStatus.complete,
        ),
      );

      expect(downloader.hasCustomSettings, isTrue);

      final result = await downloader.resetSyncSettings();

      expect(result, isA<Ok>());
      expect(downloader.downloadFavorites, isFalse);
      expect(downloader.syncQuality, SyncQuality.compressed);
      expect(downloader.syncFolderIsDefault, isTrue);
      expect(downloader.syncFolder, appDir);
      expect(downloader.hasCustomSettings, isFalse);

      expect(
        await keyValue.loadBool(SongDownloader.favoritesDownloadKey),
        isFalse,
      );
      expect(
        await keyValue.loadString(SongDownloader.syncQualityKey),
        'compressed',
      );
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);

      expect(File(path.join(appDir, 'keep1')).readAsStringSync(), 'keep');
      expect(File(path.join(appDir, 'fav1')).existsSync(), isFalse);
      expect(File(path.join(customDir.path, 'fav1')).existsSync(), isFalse);
      expect(
        File(path.join(customDir.path, 'My own track.mp3')).existsSync(),
        isTrue,
      );
    });

    test('prunes favorite-only nested layout files and local_songs rows even without in-memory status', () async {
      when(() => repo.getStarredSongs())
          .thenAnswer((_) async => const Result.ok(<Song>[]));

      final customDir = Directory(path.join(temp.path, 'custom-layout'))
        ..createSync();
      await database.managers.songDownloadTable.create(
        (o) => o(songId: 'keep1', added: DateTime.now()),
      );
      await database.managers.favoritesTable.create(
        (o) => o(
          id: 'fav1',
          type: FavoriteType.song.name,
          starred: DateTime.now(),
        ),
      );

      const keepRel = 'Artist/Keep Album/01 - Keep.mp3';
      const favRel = 'Artist/Fav Album/02 - Fav.mp3';
      final keepFile = File(
        path.join(customDir.path, 'Artist', 'Keep Album', '01 - Keep.mp3'),
      )..parent.createSync(recursive: true);
      await keepFile.writeAsString('keep-layout');
      final favFile = File(
        path.join(customDir.path, 'Artist', 'Fav Album', '02 - Fav.mp3'),
      )..parent.createSync(recursive: true);
      await favFile.writeAsString('fav-layout');
      await File(path.join(customDir.path, 'My own track.mp3'))
          .writeAsString('mine');

      await database
          .into(database.localSongsTable)
          .insert(
            db.LocalSongsTableCompanion.insert(
              uuid: 'uuid-keep',
              path: keepRel,
              serverSongId: const Value('keep1'),
              lastModified: DateTime.now(),
              scannedAt: DateTime.now(),
            ),
          );
      await database
          .into(database.localSongsTable)
          .insert(
            db.LocalSongsTableCompanion.insert(
              uuid: 'uuid-fav',
              path: favRel,
              serverSongId: const Value('fav1'),
              lastModified: DateTime.now(),
              scannedAt: DateTime.now(),
            ),
          );

      final downloader = makeDownloader();
      var layoutChanges = 0;
      downloader.onLayoutChanged = () async {
        layoutChanges++;
      };
      await downloader.resolveSyncFolder();
      await downloader.setFavoritesDownload(true);
      await downloader.setSyncFolder(customDir.path);
      // Intentionally do NOT populate _downloadStatus for fav1.

      final result = await downloader.resetSyncSettings();

      expect(result, isA<Ok>());
      expect(layoutChanges, 1);
      expect(favFile.existsSync(), isFalse);
      expect(
        File(path.join(appDir, 'Artist', 'Fav Album', '02 - Fav.mp3'))
            .existsSync(),
        isFalse,
      );
      expect(
        File(path.join(appDir, 'Artist', 'Keep Album', '01 - Keep.mp3'))
            .readAsStringSync(),
        'keep-layout',
      );
      expect(
        File(path.join(customDir.path, 'My own track.mp3')).existsSync(),
        isTrue,
      );
      final remaining = await database.select(database.localSongsTable).get();
      expect(remaining.map((r) => r.serverSongId), ['keep1']);
    });
  });
}
