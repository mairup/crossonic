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
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/playlist/sync_layout.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/converters/artist_ref_list_converter.dart';
import 'package:crossonic/data/services/database/converters/date_converter.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

/// The in-memory SAF tree shared with the folder tests: it keeps files by
/// relative path, creates directories on demand, and assigns its own document
/// URIs, so a caller that assumed the display name instead of reading the
/// result back would store a wrong value.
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

/// The native folder's card-4 layout writer: a completed transfer is rewritten
/// into `Artist/Album (Year)/NN - Title.ext` with tags, and the mapping row it
/// writes is the authority the sync reads back. The SAF path keeps its own flat
/// naming, untouched. The plugin seams are injected so the flow runs without
/// the download plugin, which a test run does not load.
void main() {
  const fixtureRoot = 'test/fixtures/local_library';
  final fixture = File(
    p.join(fixtureRoot, 'Test Artist', 'Second Album (2021)', '01 - Alpha.mp3'),
  );

  setUpAll(() {
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(
      Connection(
        baseUri: Uri.parse('http://music.example:4533'),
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

  setUp(() async {
    database = db.Database(NativeDatabase.memory());
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    repo = MockSubsonicRepository();
    keyValue = KeyValueRepository(database: database);
    favorites = MockFavoritesRepository();
    temp = await Directory.systemTemp.createTemp('sync-layout-downloader');
    appDir = p.join(temp.path, 'app-support', 'downloaded_songs');
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse('http://music.example:4533'),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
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
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  String Function() downloaderFolder = () => appDir;

  SongDownloader makeDownloader({SyncFolderSafClient? saf}) {
    final downloader = SongDownloader(
      db: database,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: repo,
      keyValue: keyValue,
      favorites: favorites,
      defaultDir: () async => appDir,
      androidBase: () async => null,
      cancelGroup: () async {},
      syncPass: () {},
      taskLocation: () async {
        final dir = downloaderFolder();
        if (dir == appDir) {
          return (
            base: BaseDirectory.applicationSupport,
            directory: 'downloaded_songs',
          );
        }
        return (base: BaseDirectory.root, directory: dir.substring(1));
      },
      enqueue: (task) async => true,
      saf: saf,
      tempDirectory: () async => temp,
    );
    downloaderFolder = () => downloader.syncFolder ?? appDir;
    return downloader;
  }

  /// A cached `song_table` row whose metadata makes a known layout. It carries
  /// the artist list, album and track so the path is not a generic fallback.
  Future<void> addCachedSong(String id) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: 'cover',
      title: 'Alpha',
      displayArtist: 'Test Artist',
      artists: Value([ArtistRef(id: 'artist-1', name: 'Test Artist')]),
      albumId: const Value('album-1'),
      albumName: const Value('Second Album'),
      trackNr: const Value(1),
      discNr: const Value(1),
      releaseDate: Value(Date(year: 2021, month: null, day: null)),
      contentType: const Value('audio/mpeg'),
      bitRate: const Value(192),
      updated: DateTime.now(),
    ),
  );

  /// The relative layout path [syncRelativePath] computes for [id]'s cached
  /// row, so the test asserts against the production name and not a guess.
  Future<String> layoutPathFor(String id) async {
    final row = await database.managers.songTable
        .filter((f) => f.id(id))
        .getSingleOrNull();
    return syncRelativePath(songFromDbRow(row!), extension: '.mp3');
  }

  /// Registers [id] in the offline library, the way a per-song download does.
  Future<void> addToLibrary(String id) => database.managers.songDownloadTable
      .create((o) => o(songId: id, added: DateTime.now()));

  DownloadTask taskFor(String id) => DownloadTask(
    group: 'song_download',
    url: 'http://music.example:4533/rest/download?id=$id',
    filename: id,
    taskId: id,
  );

  /// Writes the fixture bytes to `<appDir>/<id>`, the file a transfer leaves.
  Future<File> landFlat(String id) async {
    await Directory(appDir).create(recursive: true);
    final flat = File(p.join(appDir, id));
    await fixture.copy(flat.path);
    return flat;
  }

  /// Polls until [condition] holds or the deadline passes. The finalize runs
  /// fire-and-forget from the status callback, so a zero delay may be too soon.
  Future<void> waitFor(
    Future<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('condition not met within $timeout');
  }

  Future<List<db.LocalSongsTableData>> allRows() =>
      database.select(database.localSongsTable).get();

  test(
    'a completed native download is rewritten into the layout with tags',
    () async {
      await addCachedSong('song1');
      await addToLibrary('song1');
      final flat = await landFlat('song1');
      final expected = await layoutPathFor('song1');
      final layoutFile = File(p.join(appDir, expected));

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('song1'), TaskStatus.complete),
      );

      await waitFor(() async => layoutFile.existsSync());

      expect(
        layoutFile.existsSync(),
        isTrue,
        reason: 'the layout file is written',
      );
      // the flat file is dropped once the whole finalize (layout write, album
      // cover) has run, so poll for it instead of racing the write
      await waitFor(() async => !flat.existsSync());
      expect(
        flat.existsSync(),
        isFalse,
        reason: 'the flat transfer file is gone',
      );

      final rows = await allRows();
      expect(rows, hasLength(1));
      expect(rows.single.serverSongId, 'song1');
      expect(rows.single.path, expected);
      expect(
        downloader.getPath('song1'),
        p.join(appDir, expected),
        reason: 'getPath resolves the layout file, not the flat one',
      );

      // the tags came from the cached row, so the embedding ran on the bytes
      final tags = const AudioMetadataTagReader().read(layoutFile);
      expect(tags.title, 'Alpha');
      expect(tags.album, 'Second Album');
      expect(tags.artist, 'Test Artist');
    },
  );

  test(
    'a completed transfer without cached metadata stays where it landed',
    () async {
      await addToLibrary('song1');
      final flat = await landFlat('song1');

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('song1'), TaskStatus.complete),
      );
      // give the finalize a chance to (wrongly) run before asserting it did not
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(flat.existsSync(), isTrue, reason: 'no metadata, no rewrite');
      expect(
        await allRows(),
        isEmpty,
        reason: 'no mapping row without metadata',
      );
      expect(downloader.isDownloaded('song1'), isTrue);
      expect(downloader.getPath('song1'), flat.path);
    },
  );

  test('init migrates a flat file left by an older build', () async {
    await addCachedSong('song1');
    await addToLibrary('song1');
    final flat = await landFlat('song1');
    final expected = await layoutPathFor('song1');
    final layoutFile = File(p.join(appDir, expected));

    final downloader = makeDownloader();
    // the startup path without the download plugin: the folder resolves, then
    // the reconciliation the real init() runs right after it
    await downloader.resolveSyncFolder();
    await downloader.reconcileSyncFolder({'song1'});

    expect(layoutFile.existsSync(), isTrue, reason: 'migrated into the layout');
    expect(flat.existsSync(), isFalse, reason: 'the flat file is gone');
    expect(downloader.getPath('song1'), p.join(appDir, expected));

    final rows = await allRows();
    expect(rows, hasLength(1));
    expect(rows.single.serverSongId, 'song1');
    expect(rows.single.path, expected);
  });

  test('a song that left the library takes its layout file with it', () async {
    await addCachedSong('song1');
    await addToLibrary('song1');
    await landFlat('song1');
    final expected = await layoutPathFor('song1');
    final layoutFile = File(p.join(appDir, expected));

    final downloader = makeDownloader();
    await downloader.resolveSyncFolder();
    downloader.taskStatusUpdate(
      TaskStatusUpdate(taskFor('song1'), TaskStatus.complete),
    );
    await waitFor(() async => layoutFile.existsSync());
    expect(await allRows(), hasLength(1));

    // the library membership is the song_download row; deleting it is "left
    // the library". getSong is never needed: the pass reads the mapping.
    await database.managers.songDownloadTable
        .filter((f) => f.songId('song1'))
        .delete();
    // the sync pass's reconciliation, without the download plugin: no library
    // ids and no task records left, so the row is taken as gone
    final forgotten = await downloader.reconcileLayout(<String>{}, {});
    expect(forgotten, ['song1']);

    expect(layoutFile.existsSync(), isFalse, reason: 'the file is deleted');
    expect(await allRows(), isEmpty, reason: 'the mapping row is deleted');
    expect(downloader.isDownloaded('song1'), isFalse);
  });

  test(
    'a native folder change moves the layout files and leaves foreign files',
    () async {
      await addCachedSong('song1');
      await addToLibrary('song1');
      await landFlat('song1');
      final expected = await layoutPathFor('song1');

      final downloader = makeDownloader();
      await downloader.resolveSyncFolder();
      downloader.taskStatusUpdate(
        TaskStatusUpdate(taskFor('song1'), TaskStatus.complete),
      );
      final oldLayout = File(p.join(appDir, expected));
      await waitFor(() async => oldLayout.existsSync());

      final notes = File(p.join(appDir, 'my-notes.txt'))
        ..writeAsStringSync('mine');
      final next = p.join(temp.path, 'moved');

      final result = await downloader.setSyncFolder(next);

      expect(result, isA<Ok>());
      final movedLayout = File(p.join(next, expected));
      expect(
        movedLayout.existsSync(),
        isTrue,
        reason: 'the layout file follows the folder',
      );
      expect(oldLayout.existsSync(), isFalse, reason: 'the old copy is gone');
      expect(
        notes.existsSync(),
        isTrue,
        reason: 'a file the app did not write stays in the folder',
      );
      expect(downloader.getPath('song1'), p.join(next, expected));
    },
  );

  test('a completed SAF download is rewritten into the layout with tags', () async {
    const safTree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic';
    final saf = FakeSyncFolderSafClient()..addTree(safTree);
    await keyValue.store(SongDownloader.syncFolderKey, safTree);
    await addCachedSong('song1');
    await addToLibrary('song1');
    final expected = await layoutPathFor('song1');

    // the transfer lands flat at the tree root, the way the plugin writes it
    final flatUri = await saf.copyFileToTree(
      sourcePath: fixture.path,
      treeUri: safTree,
      displayName: 'song1',
    );
    final task = UriDownloadTask.fromJson({
      'taskType': 'UriDownloadTask',
      'taskId': 'song1',
      'url': 'http://music.example:4533/rest/download?id=song1',
      'group': 'song_download',
      'directory': '',
      'filename': ':::song1::::::$flatUri:::',
    });

    final downloader = makeDownloader(saf: saf);
    await downloader.resolveSyncFolder();
    downloader.taskStatusUpdate(TaskStatusUpdate(task, TaskStatus.complete));

    await waitFor(() async => saf.trees[safTree]!.containsKey(expected));

    final layoutUri = saf.trees[safTree]![expected]!;
    final row = (await allRows()).single;
    expect(row.serverSongId, 'song1');
    expect(row.path, expected);
    expect(row.contentUri, layoutUri);
    expect(downloader.getPath('song1'), layoutUri);
    expect(
      saf.trees[safTree]!.containsKey('song1'),
      isFalse,
      reason: 'the flat transfer document is dropped',
    );

    // the tags were embedded into the tree's bytes, not just the transfer's
    final tagged = File(p.join(temp.path, 'tagged.mp3'))
      ..writeAsBytesSync(saf.docBytes[layoutUri]!);
    final tags = const AudioMetadataTagReader().read(tagged);
    expect(tags.title, 'Alpha');
    expect(tags.album, 'Second Album');
    expect(tags.artist, 'Test Artist');
  });

  test('a restored SAF transfer without a document URI is found by its name', () async {
    const safTree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic';
    final saf = FakeSyncFolderSafClient()..addTree(safTree);
    await keyValue.store(SongDownloader.syncFolderKey, safTree);
    await addCachedSong('song1');
    await addToLibrary('song1');
    final expected = await layoutPathFor('song1');
    await saf.copyFileToTree(
      sourcePath: fixture.path,
      treeUri: safTree,
      displayName: 'song1',
    );

    final downloader = makeDownloader(saf: saf);
    await downloader.resolveSyncFolder();
    // a task restored from a background transfer carries no fileUri
    downloader.taskStatusUpdate(
      TaskStatusUpdate(
        UriDownloadTask(
          directoryUri: Uri.parse(safTree),
          url: 'http://music.example:4533/rest/download?id=song1',
          filename: 'song1',
          taskId: 'song1',
        ),
        TaskStatus.complete,
      ),
    );

    await waitFor(() async => saf.trees[safTree]!.containsKey(expected));
    expect(saf.trees[safTree]!.containsKey('song1'), isFalse);
    final row = (await allRows()).single;
    expect(row.path, expected);
    expect(downloader.getPath('song1'), saf.trees[safTree]![expected]);
  });

  test('init migrates a flat SAF document left by an older build', () async {
    const safTree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic';
    final saf = FakeSyncFolderSafClient()
      ..addTree(safTree, files: {'song1': fixture.readAsBytesSync()});
    await keyValue.store(SongDownloader.syncFolderKey, safTree);
    await addCachedSong('song1');
    await addToLibrary('song1');
    final expected = await layoutPathFor('song1');

    final downloader = makeDownloader(saf: saf);
    await downloader.resolveSyncFolder();
    // the startup path without the download plugin: the folder resolves, then
    // the reconciliation the real init() runs right after it
    await downloader.reconcileSyncFolder({'song1'});

    expect(saf.trees[safTree]!.containsKey(expected), isTrue);
    expect(saf.trees[safTree]!.containsKey('song1'), isFalse);
    final row = (await allRows()).single;
    expect(row.serverSongId, 'song1');
    expect(row.path, expected);
    expect(row.contentUri, saf.trees[safTree]![expected]);
    expect(downloader.getPath('song1'), saf.trees[safTree]![expected]);
    expect(downloader.isDownloaded('song1'), isTrue);
  });

  test('a song that left the library takes its SAF layout document with it', () async {
    const safTree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic';
    final saf = FakeSyncFolderSafClient()..addTree(safTree);
    await keyValue.store(SongDownloader.syncFolderKey, safTree);
    await addCachedSong('song1');
    await addToLibrary('song1');
    final expected = await layoutPathFor('song1');
    final flatUri = await saf.copyFileToTree(
      sourcePath: fixture.path,
      treeUri: safTree,
      displayName: 'song1',
    );

    final downloader = makeDownloader(saf: saf);
    await downloader.resolveSyncFolder();
    downloader.taskStatusUpdate(
      TaskStatusUpdate(
        UriDownloadTask.fromJson({
          'taskType': 'UriDownloadTask',
          'taskId': 'song1',
          'url': 'http://music.example:4533/rest/download?id=song1',
          'group': 'song_download',
          'directory': '',
          'filename': ':::song1::::::$flatUri:::',
        }),
        TaskStatus.complete,
      ),
    );
    await waitFor(() async => saf.trees[safTree]!.containsKey(expected));

    await database.managers.songDownloadTable
        .filter((f) => f.songId('song1'))
        .delete();
    final forgotten = await downloader.reconcileLayout(<String>{}, {});

    expect(forgotten, ['song1']);
    // the song's file is gone; the album cover it wrote stays with the album
    final songDir = expected.substring(0, expected.lastIndexOf('/'));
    expect(saf.trees[safTree]!.keys, ['$songDir/cover.jpg']);
    expect(await allRows(), isEmpty, reason: 'the mapping row is deleted');
    expect(downloader.isDownloaded('song1'), isFalse);
  });

  test('a SAF folder change moves the layout documents and keeps the rows', () async {
    const firstTree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic';
    const secondTree =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FOther';
    final saf = FakeSyncFolderSafClient()
      ..addTree(firstTree)
      ..addTree(secondTree);
    await keyValue.store(SongDownloader.syncFolderKey, firstTree);
    await addCachedSong('song1');
    await addToLibrary('song1');
    final expected = await layoutPathFor('song1');
    final flatUri = await saf.copyFileToTree(
      sourcePath: fixture.path,
      treeUri: firstTree,
      displayName: 'song1',
    );

    final downloader = makeDownloader(saf: saf);
    await downloader.resolveSyncFolder();
    downloader.taskStatusUpdate(
      TaskStatusUpdate(
        UriDownloadTask.fromJson({
          'taskType': 'UriDownloadTask',
          'taskId': 'song1',
          'url': 'http://music.example:4533/rest/download?id=song1',
          'group': 'song_download',
          'directory': '',
          'filename': ':::song1::::::$flatUri:::',
        }),
        TaskStatus.complete,
      ),
    );
    await waitFor(() async => saf.trees[firstTree]!.containsKey(expected));
    final beforeMove = List<int>.from(
      saf.docBytes[saf.trees[firstTree]![expected]!]!,
    );

    final result = await downloader.setSyncFolder(secondTree);

    expect(result, isA<Ok>());
    expect(saf.trees[firstTree], isEmpty, reason: 'the old tree is left empty');
    expect(saf.trees[secondTree]!.containsKey(expected), isTrue);
    final movedUri = saf.trees[secondTree]![expected]!;
    final row = (await allRows()).single;
    expect(row.path, expected, reason: 'the layout path follows the file');
    expect(row.contentUri, movedUri);
    expect(downloader.getPath('song1'), movedUri);
    expect(saf.docBytes[movedUri], beforeMove);
  });
}
