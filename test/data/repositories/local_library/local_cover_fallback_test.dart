/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_fallback.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart'
    show folderCoverIdFor;
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:file/memory.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {
  @override
  void addListener(void Function() listener) {}

  @override
  void removeListener(void Function() listener) {}
}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

const fixtureRoot = 'test/fixtures/local_library';
const safTreeUri = 'content://tree/music';

/// A fixture track whose mp3 carries an embedded APIC picture.
const openingPath = 'Test Artist/First Album (2019)/01 - Opening Track.mp3';
const firstAlbumDir = 'Test Artist/First Album (2019)';

/// A fixture track with no embedded art (an ogg).
const betaPath = 'Test Artist/Second Album (2021)/02 - Beta.ogg';
const secondAlbumDir = 'Test Artist/Second Album (2021)';

/// A fixture track with no embedded art (an opus).
const deltaPath = 'Test Artist/Second Album (2021)/04 - Delta.opus';

const pngSignature = [0x89, 0x50, 0x4E, 0x47];

List<int> pngOf({required int red}) {
  final image = img.Image(width: 4, height: 4)
    ..clear(img.ColorRgb8(red, 20, 30));
  return img.encodePng(image);
}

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

/// An in-memory [SyncFolderSafClient] serving a fixed byte map with
/// `content://` document URIs.
class FakeSyncFolderSafClient implements SyncFolderSafClient {
  FakeSyncFolderSafClient(this.bytesByPath);

  final Map<String, List<int>> bytesByPath;
  final Map<String, String> docUriByPath = {};

  String _docUri(String path) =>
      'content://mock/document/${Uri.encodeComponent(path)}';

  @override
  Future<String?> pickDirectory({String? initialUri}) async => null;

  @override
  Future<Result<void>> validateTreeUri(String treeUri) async {
    return const Result.ok(null);
  }

  @override
  Future<Map<String, String>> listChildren(String treeUri) async => {};

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async {
    return bytesByPath.entries.map((entry) {
      final uri = docUriByPath.putIfAbsent(entry.key, () => _docUri(entry.key));
      return SafTreeEntry(
        relativePath: entry.key,
        documentUri: uri,
        lastModified: DateTime.utc(2024, 1, 1, 12),
        size: entry.value.length,
      );
    }).toList();
  }

  @override
  Future<bool> deleteDocument(String documentUri) async => true;

  @override
  Future<String> copyFileToTree({
    required String sourcePath,
    required String treeUri,
    required String displayName,
    String? existingDocUri,
  }) async => throw UnimplementedError();

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async {
    final match = docUriByPath.entries
        .where((e) => e.value == sourceDocUri)
        .firstOrNull;
    if (match == null) {
      throw StateError('Source SAF document missing: $sourceDocUri');
    }
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytesByPath[match.key]!);
  }

  @override
  Future<String> copyDocumentToTree({
    required String sourceDocUri,
    required String destTreeUri,
    required String displayName,
    String? existingDocUri,
  }) async => throw UnimplementedError();

  @override
  Future<String> ensureDirectory({
    required String treeUri,
    required String relativePath,
  }) async => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory music;
  late Directory safTemp;
  late db.Database database;
  late CoverRepository cache;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('cover_fallback_test');
    music = Directory(p.join(temp.path, 'music'));
    copyDirectory(Directory(fixtureRoot), music);
    safTemp = Directory(p.join(temp.path, 'saf-temp'))
      ..createSync(recursive: true);
    // getTemporaryDirectory (the SAF materialize target) lands in safTemp;
    // the cover cache itself lives in the memory filesystem, so the two never
    // mix on the real disk
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => safTemp.path,
        );
    database = db.Database(NativeDatabase.memory());
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(false);
    when(() => auth.servers).thenReturn(const []);
    cache = CoverRepository(
      authRepository: auth,
      subsonicRepository: MockSubsonicRepository(),
      database: database,
      persistBytesInRow: true,
      fs: MemoryFileSystem(),
    );
  });

  tearDown(() async {
    await database.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  LocalLibrarySource libraryFor(String folder) =>
      LocalLibrarySource(database: database, folder: folder);

  LocalCoverFallback fallbackFor({String? folder, SyncFolderSafClient? saf}) =>
      LocalCoverFallback(
        cache: cache,
        database: database,
        library: libraryFor(folder ?? music.path),
        saf: saf,
      );

  Future<void> insertRow({
    required String uuid,
    required String path,
    String? coverId,
    String? contentUri,
  }) async {
    await database
        .into(database.localSongsTable)
        .insert(
          db.LocalSongsTableCompanion.insert(
            uuid: uuid,
            path: path,
            contentUri: Value(contentUri),
            coverId: Value(coverId),
            hasCover: Value(coverId != null),
            lastModified: DateTime.now(),
            scannedAt: DateTime.now(),
          ),
        );
  }

  test('re-derives embedded art after the cache lost its bytes', () async {
    await insertRow(uuid: 'u-opening', path: openingPath, coverId: 'u-opening');
    final fallback = fallbackFor();

    final bytes = await fallback.readCoverBytes('u-opening', 512);

    expect(bytes, isNotNull);
    expect(bytes!.take(4).toList(), pngSignature);
    // the re-derived bytes are cached under the requested size
    expect(await cache.readCoverBytes('u-opening', 512), bytes);
    // and the read path no longer depends on the folder or the source file:
    // with the music file gone, the cache still serves
    File(p.join(music.path, openingPath)).deleteSync();
    expect(await fallback.readCoverBytes('u-opening', 512), bytes);
  });

  test('re-derives the folder image for a folder-art album', () async {
    final folderCoverId = folderCoverIdFor(secondAlbumDir);
    await insertRow(uuid: 'u-beta', path: betaPath, coverId: folderCoverId);
    final coverBytes = pngOf(red: 120);
    File(p.join(music.path, secondAlbumDir, 'cover.jpg')).writeAsBytesSync(
      coverBytes,
    );
    final fallback = fallbackFor();

    // the album tile carries the scoped id, the song row the unscoped one
    final scoped = await fallback.readCoverBytes(
      'local:$folderCoverId',
      512,
    );
    expect(scoped, coverBytes);
    final unscoped = await fallback.readCoverBytes(folderCoverId, 512);
    expect(unscoped, coverBytes);
    // the source file has no embedded art: the folder image is the source
    expect(
      await cache.readCoverBytes(folderCoverId, 512),
      isNotNull,
      reason: 'the re-derived art is cached',
    );
  });

  test('prefers the embedded art of a uuid-covered track', () async {
    // the track carries embedded art and the directory a different cover.jpg:
    // the uuid id names the embedded source, so the embedded art wins
    final expectedCover = const AudioMetadataTagReader()
        .read(File(p.join(music.path, openingPath)))
        .cover;
    expect(expectedCover, isNotNull, reason: 'the fixture carries APIC art');
    await insertRow(
      uuid: 'u-opening',
      path: openingPath,
      coverId: 'u-opening',
    );
    final folderBytes = pngOf(red: 250);
    File(p.join(music.path, firstAlbumDir, 'cover.jpg')).writeAsBytesSync(
      folderBytes,
    );
    final fallback = fallbackFor();

    final bytes = await fallback.readCoverBytes('u-opening', 512);

    expect(bytes, isNotNull);
    expect(bytes!.take(4).toList(), pngSignature);
    expect(bytes, expectedCover, reason: 'the embedded art, not the folder image');
    expect(bytes, isNot(folderBytes));
  });

  test('one attempt per (coverId, size) per run', () async {
    await insertRow(uuid: 'u-delta', path: deltaPath, coverId: 'u-delta');
    final fallback = fallbackFor();

    // no embedded art and no folder image yet: nothing to re-derive
    expect(await fallback.readCoverBytes('u-delta', 512), isNull);

    // art appears on disk afterwards: the run does not retry this pair, so a
    // tile rebuild storm cannot re-read the library for every frame
    File(
      p.join(music.path, secondAlbumDir, 'cover.jpg'),
    ).writeAsBytesSync(pngOf(red: 30));
    expect(await fallback.readCoverBytes('u-delta', 512), isNull);

    // a different size gets its own single attempt
    expect(
      await fallback.readCoverBytes('u-delta', 256),
      isNotNull,
      reason: 'a new (coverId, size) pair attempts once',
    );
  });

  test('never re-derives a remote server cover id', () async {
    await insertRow(uuid: 'u-opening', path: openingPath, coverId: 'u-opening');
    final fallback = fallbackFor();

    expect(await fallback.readCoverBytes('srv-a:u-opening', 512), isNull);
    expect(await cache.readCoverBytes('srv-a:u-opening', 512), isNull);
  });

  test('an unknown cover id resolves to nothing', () async {
    final fallback = fallbackFor();
    expect(await fallback.readCoverBytes('nobody-holds-this-id', 512), isNull);
  });

  test(
    'reads embedded art through a SAF tree and cleans up the temp copy',
    () async {
      final fixtureBytes = File(p.join(fixtureRoot, openingPath))
          .readAsBytesSync();
      final saf = FakeSyncFolderSafClient({'Album/01 - Song.mp3': fixtureBytes});
      final docUri = (await saf.listTree(safTreeUri)).single.documentUri;
      await insertRow(
        uuid: 'u-saf',
        path: 'Album/01 - Song.mp3',
        coverId: 'u-saf',
        contentUri: docUri,
      );
      final fallback = fallbackFor(folder: safTreeUri, saf: saf);

      final bytes = await fallback.readCoverBytes('u-saf', 512);

      expect(bytes, isNotNull);
      expect(bytes!.take(4).toList(), pngSignature);
      expect(safTemp.listSync(), isEmpty, reason: 'the temp copy is deleted');
    },
  );

  test('reads the folder image through a SAF tree', () async {
    final betaBytes = File(p.join(fixtureRoot, betaPath)).readAsBytesSync();
    final coverBytes = pngOf(red: 90);
    final saf = FakeSyncFolderSafClient({
      'Album/02 - Beta.ogg': betaBytes,
      'Album/cover.jpg': coverBytes,
    });
    final entries = await saf.listTree(safTreeUri);
    final docUri = entries
        .firstWhere((e) => e.relativePath == 'Album/02 - Beta.ogg')
        .documentUri;
    await insertRow(
      uuid: 'u-saf-folder',
      path: 'Album/02 - Beta.ogg',
      coverId: folderCoverIdFor('Album'),
      contentUri: docUri,
    );
    final fallback = fallbackFor(folder: safTreeUri, saf: saf);

    final bytes = await fallback.readCoverBytes(
      folderCoverIdFor('Album'),
      512,
    );

    expect(bytes, coverBytes);
    expect(safTemp.listSync(), isEmpty, reason: 'the temp copy is deleted');
  });
}