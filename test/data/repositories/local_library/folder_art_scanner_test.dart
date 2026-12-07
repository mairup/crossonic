/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// A [LocalCoverStore] recording every cover it is handed.
class RecordingCoverStore implements LocalCoverStore {
  final List<String> order = [];
  final Map<String, List<int>> covers = {};

  /// Ids whose bytes are gone, as after the OS cleared the cache directory:
  /// the row may still exist, but nothing can be read from it.
  final Set<String> evicted = {};

  @override
  Future<bool> hasReadyCover(String coverId) async =>
      !evicted.contains(coverId);

  @override
  Future<void> putCover(String coverId, List<int> bytes) async {
    order.add(coverId);
    covers[coverId] = List<int>.from(bytes);
    evicted.remove(coverId);
  }
}

/// A [LocalCoverStore] whose every put fails, as a full or broken cover
/// cache would.
class FailingCoverStore implements LocalCoverStore {
  @override
  Future<bool> hasReadyCover(String coverId) async => false;

  @override
  Future<void> putCover(String coverId, List<int> bytes) async =>
      throw StateError('cover cache is full');
}

/// An in-memory [SyncFolderSafClient] serving the fixture tree with
/// `content://` document URIs and a fixed modification time.
class FakeSyncFolderSafClient implements SyncFolderSafClient {
  static final fixedMtime = DateTime.utc(2024, 1, 1, 12);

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
        lastModified: fixedMtime,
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
      throw const AppException('Source SAF document missing');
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

const coverFixturePath = 'test/fixtures/local_library';
const safTreeUri = 'content://tree/music';

const firstAlbumDir = 'Test Artist/First Album (2019)';
const secondAlbumDir = 'Test Artist/Second Album (2021)';

const untaggedDir = 'Untagged Artist/Untagged Album (2020)';
const secondUntaggedDir = 'Untagged Artist/Second (2021)';

const openingPath = '$firstAlbumDir/01 - Opening Track.mp3';
const thirdPath = '$firstAlbumDir/02 - Third Track.ogg';

const betaPath = '$secondAlbumDir/02 - Beta.ogg';
const gammaPath = '$secondAlbumDir/03 - Gamma.flac';
const deltaPath = '$secondAlbumDir/04 - Delta.opus';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory music;
  late db.Database database;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('folder_art_test');
    music = Directory(p.join(temp.path, 'music'));
    copyDirectory(Directory(coverFixturePath), music);
    database = db.Database(NativeDatabase.memory());
  });

  tearDown(() async {
    await database.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  LocalLibraryScanner scannerFor(LocalCoverStore? store) => LocalLibraryScanner(
    database: database,
    source: FileSystemTreeSource(music.path),
    coverStore: store,
  );

  void buildUntaggedDir(String directory, List<String> sourceFiles) {
    for (final source in sourceFiles) {
      final name = p.basename(source);
      final target = File(p.join(music.path, directory, name));
      target.parent.createSync(recursive: true);
      File(p.join(music.path, source)).copySync(target.path);
    }
  }

  Future<void> writeCover(
    Directory music,
    String directory,
    String name,
    List<int> bytes,
  ) async {
    final file = File(p.join(music.path, directory, name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    expect(file.existsSync(), isTrue);
  }

  Future<db.LocalSongsTableData> rowFor(String path) async {
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.path.equals(path))).get();
    expect(rows, hasLength(1), reason: 'expected one row for $path');
    return rows.single;
  }

  group('folder art', () {
    test(
      'attaches one folder cover to every track of an untagged album',
      () async {
        buildUntaggedDir(untaggedDir, [betaPath, gammaPath, deltaPath]);
        final folderCover = pngOf(red: 120);
        await writeCover(music, untaggedDir, 'cover.jpg', folderCover);

        final store = RecordingCoverStore();
        final report = await scannerFor(store).scan();

        final folderCoverId = folderCoverIdFor(untaggedDir);
        for (final name in [
          '02 - Beta.ogg',
          '03 - Gamma.flac',
          '04 - Delta.opus',
        ]) {
          final row = await rowFor('$untaggedDir/$name');
          expect(row.hasCover, isTrue, reason: name);
          expect(row.coverId, folderCoverId, reason: name);
        }

        expect(store.covers[folderCoverId], folderCover);
        expect(store.order.where((id) => id == folderCoverId), hasLength(1));
        // four embedded covers in the fixtures plus the one folder cover
        expect(report.coversExtracted, 5);
      },
    );

    test('embedded art wins over a folder cover', () async {
      final folderCover = pngOf(red: 200);
      await writeCover(music, firstAlbumDir, 'cover.jpg', folderCover);

      final store = RecordingCoverStore();
      await scannerFor(store).scan();

      final opening = await rowFor(openingPath);
      expect(opening.coverId, opening.uuid);
      final embedded = store.covers[opening.uuid]!;
      expect(embedded.take(4).toList(), pngSignature);
      expect(embedded, isNot(equals(folderCover)));

      final third = await rowFor(thirdPath);
      expect(third.coverId, folderCoverIdFor(firstAlbumDir));
    });

    test(
      're-extracts local art whose cached bytes were evicted',
      () async {
        final folderCover = pngOf(red: 170);
        await writeCover(music, firstAlbumDir, 'cover.jpg', folderCover);

        final store = RecordingCoverStore();
        await scannerFor(store).scan();

        final folderCoverId = folderCoverIdFor(firstAlbumDir);
        final third = await rowFor(thirdPath);
        expect(third.coverId, folderCoverId);
        final opening = await rowFor(openingPath);
        expect(opening.coverId, opening.uuid);

        // the OS cleared the cache directory: the rows survive, the bytes do
        // not, and a local cover has no server to re-fetch it from
        store.evicted.add(folderCoverId);
        store.evicted.add(opening.uuid);

        await scannerFor(store).scan();

        // folder art is re-read from the directory, embedded art from the file
        expect(store.order.where((id) => id == folderCoverId), hasLength(2));
        expect(store.order.where((id) => id == opening.uuid), hasLength(2));
        expect(store.evicted, isEmpty);
        expect(
          store.covers[folderCoverId],
          folderCover,
          reason: 'the album art must come back byte for byte',
        );
      },
    );


    test(
      'prefers cover.jpg over folder.png and folder.jpg over cover.png',
      () async {
        buildUntaggedDir(untaggedDir, [betaPath, gammaPath, deltaPath]);
        await writeCover(music, untaggedDir, 'folder.png', pngOf(red: 30));
        final coverJpg = pngOf(red: 60);
        await writeCover(music, untaggedDir, 'cover.jpg', coverJpg);

        buildUntaggedDir(secondUntaggedDir, [gammaPath, deltaPath]);
        await writeCover(music, secondUntaggedDir, 'cover.png', pngOf(red: 90));
        final folderJpg = pngOf(red: 150);
        await writeCover(music, secondUntaggedDir, 'folder.jpg', folderJpg);

        final store = RecordingCoverStore();
        await scannerFor(store).scan();

        expect(store.covers[folderCoverIdFor(untaggedDir)], coverJpg);
        expect(store.covers[folderCoverIdFor(secondUntaggedDir)], folderJpg);
      },
    );

    test(
      'keeps the cover id across rescans without storing it again',
      () async {
        buildUntaggedDir(untaggedDir, [betaPath, gammaPath, deltaPath]);
        await writeCover(music, untaggedDir, 'cover.jpg', pngOf(red: 120));

        final store = RecordingCoverStore();
        final scanner = scannerFor(store);
        await scanner.scan();

        final folderCoverId = folderCoverIdFor(untaggedDir);
        final firstIds = <String, String?>{};
        for (final name in [
          '02 - Beta.ogg',
          '03 - Gamma.flac',
          '04 - Delta.opus',
        ]) {
          firstIds[name] = (await rowFor('$untaggedDir/$name')).coverId;
          expect(firstIds[name], folderCoverId, reason: name);
        }
        final orderLength = store.order.length;

        final rescan = await scanner.scan();
        expect(rescan.coversExtracted, 0);
        expect(store.order, hasLength(orderLength));
        for (final name in firstIds.keys) {
          expect((await rowFor('$untaggedDir/$name')).coverId, firstIds[name]);
        }
      },
    );

    test(
      'backfills folder art onto rows indexed before the image existed',
      () async {
        buildUntaggedDir(untaggedDir, [betaPath, gammaPath, deltaPath]);

        final store = RecordingCoverStore();
        await scannerFor(store).scan();

        final firstUuids = <String, String>{};
        for (final name in [
          '02 - Beta.ogg',
          '03 - Gamma.flac',
          '04 - Delta.opus',
        ]) {
          final row = await rowFor('$untaggedDir/$name');
          expect(row.hasCover, isFalse, reason: name);
          firstUuids[name] = row.uuid;
        }

        await writeCover(music, untaggedDir, 'cover.jpg', pngOf(red: 120));

        final rescan = await scannerFor(store).scan();
        expect(rescan.updated, 0);
        expect(rescan.skipped, greaterThanOrEqualTo(3));

        final folderCoverId = folderCoverIdFor(untaggedDir);
        for (final entry in firstUuids.entries) {
          final row = await rowFor('$untaggedDir/${entry.key}');
          expect(row.uuid, entry.value, reason: entry.key);
          expect(row.hasCover, isTrue, reason: entry.key);
          expect(row.coverId, folderCoverId, reason: entry.key);
        }
      },
    );

    test(
      'picks up a replaced folder cover on the next scan',
      () async {
        buildUntaggedDir(untaggedDir, [betaPath, gammaPath, deltaPath]);
        final v1 = pngOf(red: 120);
        await writeCover(music, untaggedDir, 'cover.jpg', v1);

        final store = RecordingCoverStore();
        await scannerFor(store).scan();

        final folderCoverId = folderCoverIdFor(untaggedDir);
        expect(store.covers[folderCoverId], v1);

        // the user swaps the artwork on disk: same name, different bytes and
        // a fresh mtime. The next scan must re-read it and hand the new bytes
        // to the store, not keep the cached v1.
        final v2 = pngOf(red: 250);
        await writeCover(music, untaggedDir, 'cover.jpg', v2);

        final rescan = await scannerFor(store).scan();

        expect(store.covers[folderCoverId], v2);
        expect(rescan.coversExtracted, greaterThanOrEqualTo(1));
        for (final name in [
          '02 - Beta.ogg',
          '03 - Gamma.flac',
          '04 - Delta.opus',
        ]) {
          final row = await rowFor('$untaggedDir/$name');
          expect(row.hasCover, isTrue, reason: name);
          expect(row.coverId, folderCoverId, reason: name);
        }
      },
    );

    test(
      'a failed folder-cover store leaves the row indexed without a cover id',
      () async {
        buildUntaggedDir(untaggedDir, [betaPath, gammaPath, deltaPath]);
        await writeCover(music, untaggedDir, 'cover.jpg', pngOf(red: 120));

        final report = await scannerFor(FailingCoverStore()).scan();

        // the scan survives the store failure: no file is marked unreadable
        // because of art, and the row simply claims no cover
        for (final name in [
          '02 - Beta.ogg',
          '03 - Gamma.flac',
          '04 - Delta.opus',
        ]) {
          final row = await rowFor('$untaggedDir/$name');
          expect(row.state, 'indexed', reason: name);
          expect(row.hasCover, isFalse, reason: name);
          expect(row.coverId, isNull, reason: name);
        }
        expect(report.coversExtracted, 0);
      },
    );

    test(
      'retries a folder cover whose store failed on the next scan',
      () async {
        buildUntaggedDir(untaggedDir, [betaPath, gammaPath, deltaPath]);
        await writeCover(music, untaggedDir, 'cover.jpg', pngOf(red: 120));

        await scannerFor(FailingCoverStore()).scan();

        // the cache recovered: the next scan attaches the art again
        final store = RecordingCoverStore();
        final rescan = await scannerFor(store).scan();

        final folderCoverId = folderCoverIdFor(untaggedDir);
        for (final name in [
          '02 - Beta.ogg',
          '03 - Gamma.flac',
          '04 - Delta.opus',
        ]) {
          final row = await rowFor('$untaggedDir/$name');
          expect(row.hasCover, isTrue, reason: name);
          expect(row.coverId, folderCoverId, reason: name);
        }
        expect(store.covers[folderCoverId], pngOf(red: 120));
        expect(rescan.coversExtracted, greaterThanOrEqualTo(1));
      },
    );

    test(
      'reads folder art through a SAF tree and cleans up the temporary copy',
      () async {
        final bytesByPath = <String, List<int>>{
          'Album/01 - Song.ogg': File(p.join(coverFixturePath, betaPath))
              .readAsBytesSync(),
          'Album/cover.jpg': pngOf(red: 200),
        };
        final saf = FakeSyncFolderSafClient(bytesByPath);
        final copyDir = Directory(p.join(temp.path, 'saf-temp'));
        copyDir.createSync(recursive: true);

        final source = SafTreeSource(
          saf,
          safTreeUri,
          tempDirectory: () async => copyDir,
        );
        final store = RecordingCoverStore();
        final report = await LocalLibraryScanner(
          database: database,
          source: source,
          coverStore: store,
        ).scan();

        expect(report.indexed, 1);
        final row = await rowFor('Album/01 - Song.ogg');
        expect(row.hasCover, isTrue);
        expect(row.coverId, folderCoverIdFor('Album'));
        expect(store.covers[row.coverId], bytesByPath['Album/cover.jpg']);

        expect(copyDir.listSync(), isEmpty);
      },
    );
  });
}