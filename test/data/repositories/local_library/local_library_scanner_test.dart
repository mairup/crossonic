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
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/scan_worker.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class TestCoverRepository extends CoverRepository {
  TestCoverRepository({
    required super.authRepository,
    required super.subsonicRepository,
    required super.database,
  });

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async => null;

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) async => throw UnimplementedError();

  @override
  Future<void> removeFile(String key) async {}
}

/// A [LocalCoverStore] recording every cover it is handed.
class RecordingCoverStore implements LocalCoverStore {
  final List<String> order = [];
  final Map<String, List<int>> covers = {};

  @override
  Future<bool> hasReadyCover(String coverId) async => true;

  @override
  Future<void> putCover(String coverId, List<int> bytes) async {
    order.add(coverId);
    covers[coverId] = List<int>.from(bytes);
  }
}

/// A [LocalCoverStore] whose every put fails, as a full or broken cover
/// cache would.
class FailingCoverStore implements LocalCoverStore {
  @override
  Future<bool> hasReadyCover(String coverId) async => true;

  @override
  Future<void> putCover(String coverId, List<int> bytes) async {
    throw const FileSystemException('cover store is unavailable');
  }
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
const splitAlbumDir = 'Other Artist/Split Album (2020)';
const soloEpDir = 'Other Artist/Solo EP (2022)';

const openingPath = '$firstAlbumDir/01 - Opening Track.mp3';
const alphaPath = '$secondAlbumDir/01 - Alpha.mp3';
const onePath = '$splitAlbumDir/01 - One.flac';
const epsilonPath = '$secondAlbumDir/05 - Epsilon.m4a';
const corruptPath = '$firstAlbumDir/05 - Corrupt.mp3';
const brokenPath = '$soloEpDir/04 - Broken.flac';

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
    temp = Directory.systemTemp.createTempSync('local_library_test');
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

  Future<List<db.LocalSongsTableData>> allRows() =>
      database.select(database.localSongsTable).get();

  Future<db.LocalSongsTableData> rowFor(String path) async {
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.path.equals(path))).get();
    expect(rows, hasLength(1), reason: 'expected one row for $path');
    return rows.single;
  }

  Future<String> uuidFor(String path) async => (await rowFor(path)).uuid;

  test(
    'full scan indexes readable files and records unreadable ones',
    () async {
      final report = await scannerFor(null).scan();

      expect(report.indexed, 18);
      expect(report.unreadable, 2);
      expect(report.updated, 0);
      expect(report.removed, 0);

      final rows = await allRows();
      expect(rows, hasLength(20));

      final opening = await rowFor(openingPath);
      expect(opening.title, 'Opening Track');
      expect(opening.artist, 'Test Artist');
      expect(opening.albumArtist, 'Test Artist');
      expect(opening.album, 'First Album');
      expect(opening.trackNumber, 1);
      expect(opening.discNumber, 1);
      expect(opening.year, 2019);
      expect(opening.genre, 'Rock');
      expect(opening.codec, 'mp3');
      expect(opening.bitrate, 128000);
      expect(opening.sampleRate, 44100);
      expect(opening.durationMs, greaterThan(0));
      expect(opening.fileSize, greaterThan(0));
      expect(opening.contentUri, isNull);
      expect(opening.state, 'indexed');
      expect(opening.hasCover, isTrue);
      expect(opening.coverId, opening.uuid);
      expect(opening.artists, ['Test Artist']);

      final bonus = await rowFor('$firstAlbumDir/04 - Bonus Disc Track.mp3');
      expect(bonus.discNumber, 2);
      expect(bonus.trackNumber, 1);

      final third = await rowFor('$firstAlbumDir/02 - Third Track.ogg');
      expect(third.albumArtist, 'Test Artist');
      expect(third.codec, 'ogg');

      final fourth = await rowFor('$firstAlbumDir/03 - Fourth Track.flac');
      expect(fourth.sampleRate, 44100);
      expect(fourth.codec, 'flac');

      final delta = await rowFor('$secondAlbumDir/04 - Delta.opus');
      expect(delta.sampleRate, 48000);
      expect(delta.album, 'Second Album');
      expect(delta.codec, 'opus');

      final epsilon = await rowFor(epsilonPath);
      expect(epsilon.bitrate, isNull);
      expect(epsilon.title, 'Epsilon');
      expect(epsilon.artist, 'Test Artist');
      expect(epsilon.codec, 'm4a');
      // MP4 has no readable album artist atom in the tag library, so the
      // scanner falls back to the track artist (the same rule Navidrome uses).
      expect(epsilon.albumArtist, 'Test Artist');

      final one = await rowFor(onePath);
      expect(one.artist, 'Other Artist');
      expect(one.albumArtist, 'Test Artist');

      for (final path in [corruptPath, brokenPath]) {
        final row = await rowFor(path);
        expect(row.state, 'unreadable', reason: path);
        expect(row.title, isNull, reason: path);
        expect(row.album, isNull, reason: path);
        expect(row.artist, isNull, reason: path);
      }

      // The scanner writes each row's container format from its extension.
      for (final row in await allRows()) {
        expect(
          row.codec,
          p.extension(row.path).substring(1).toLowerCase(),
          reason: row.path,
        );
      }
    },
  );

  test('incremental rescans skip, update, add and remove files', () async {
    final scanner = scannerFor(null);
    await scanner.scan();
    final openingUuid = await uuidFor(openingPath);

    final unchanged = await scanner.scan();
    expect(unchanged.indexed, 0);
    expect(unchanged.updated, 0);
    expect(unchanged.removed, 0);
    expect(unchanged.skipped, 20);
    expect(await uuidFor(openingPath), openingUuid);

    final betaFile = File(p.join(music.path, secondAlbumDir, '02 - Beta.ogg'));
    final betaUuid = await uuidFor('$secondAlbumDir/02 - Beta.ogg');
    final newTime = DateTime(2025, 6, 1, 8, 30);
    betaFile.setLastModifiedSync(newTime);

    final updatedReport = await scanner.scan();
    expect(updatedReport.updated, 1);
    expect(updatedReport.skipped, 19);
    final beta = await rowFor('$secondAlbumDir/02 - Beta.ogg');
    expect(beta.lastModified, newTime);
    expect(beta.uuid, betaUuid);
    expect(await uuidFor(openingPath), openingUuid);

    File(p.join(music.path, firstAlbumDir, '02 - Third Track.ogg'))
        .copySync(p.join(music.path, firstAlbumDir, '06 - Added.ogg'));

    final addedReport = await scanner.scan();
    expect(addedReport.indexed, 1);
    expect(await rowFor('$firstAlbumDir/06 - Added.ogg'), isNotNull);
    expect(await uuidFor(openingPath), openingUuid);

    File(p.join(music.path, soloEpDir, '06 - Acoustic.ogg')).deleteSync();

    final removedReport = await scanner.scan();
    expect(removedReport.removed, 1);
    final removedRows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.path.equals('$soloEpDir/06 - Acoustic.ogg'))).get();
    expect(removedRows, isEmpty);
    expect(await uuidFor(openingPath), openingUuid);
  });

  test('covers are extracted once and matched to the carrying file', () async {
    final store = RecordingCoverStore();
    final scanner = scannerFor(store);

    final report = await scanner.scan();
    expect(report.coversExtracted, 4);
    expect(store.order, hasLength(4));

    final expected = {
      for (final path in [openingPath, alphaPath, onePath, epsilonPath])
        await uuidFor(path),
    };
    expect(store.covers.keys.toSet(), expected);
    for (final bytes in store.covers.values) {
      expect(bytes.take(4).toList(), [
        0x89,
        0x50,
        0x4E,
        0x47,
      ], reason: 'embedded art is a PNG');
    }

    final rescan = await scanner.scan();
    expect(rescan.coversExtracted, 0);
    expect(store.order, hasLength(4));
  });

  test('CoverRepository.putCover writes the cache file and a row', () async {
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(true);
    final repository = TestCoverRepository(
      authRepository: auth,
      subsonicRepository: MockSubsonicRepository(),
      database: database,
    );
    repository.overrideCacheDir(temp.path);
    await pumpEventQueue();

    final bytes = List<int>.generate(1024, (i) => i % 256);
    await repository.putCover('cover-uuid', bytes);

    final file = await repository.cacheFile('cover-uuid', 1024);
    expect(file.existsSync(), isTrue);
    expect(file.readAsBytesSync(), bytes);

    final rows = await (database.select(
      database.coverCacheTable,
    )..where((t) => t.coverId.equals('cover-uuid'))).get();
    expect(rows, hasLength(1));
    expect(rows.single.coverId, 'cover-uuid');
    expect(rows.single.size, 1024);
    expect(rows.single.fileFullyWritten, isTrue);

    await repository.dispose();
  });

  test(
    'SAF source reads documents through content URIs and cleans up',
    () async {
      final bytesByPath = <String, List<int>>{};
      for (final entity in music.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        if (!isLocalAudioFile(entity.path)) continue;
        bytesByPath[p.relative(entity.path, from: music.path)] = entity
            .readAsBytesSync();
      }
      final saf = FakeSyncFolderSafClient(bytesByPath);
      final copyDir = Directory(p.join(temp.path, 'saf-copy'));
      copyDir.createSync(recursive: true);

      final source = SafTreeSource(
        saf,
        safTreeUri,
        tempDirectory: () async => copyDir,
      );
      final report = await LocalLibraryScanner(
        database: database,
        source: source,
      ).scan();

      expect(report.indexed, 18);
      expect(report.unreadable, 2);

      final rows = await allRows();
      expect(rows, hasLength(20));
      for (final row in rows) {
        expect(row.contentUri, saf.docUriByPath[row.path], reason: row.path);
        expect(row.contentUri, startsWith('content://'));
      }

      expect(copyDir.listSync(), isEmpty);
    },
  );

  test('views group scanned songs into albums and artists', () async {
    await scannerFor(null).scan();

    final albums = await database.select(database.localAlbums).get();
    expect(albums, hasLength(4));

    db.LocalAlbum album(String name) =>
        albums.firstWhere((a) => a.album == name);

    final first = album('First Album');
    expect(first.albumArtist, 'Test Artist');
    expect(first.year, 2019);
    expect(first.songCount, 4);
    expect(first.coverSource, isNotNull);

    final second = album('Second Album');
    expect(second.albumArtist, 'Test Artist');
    expect(second.year, 2021);
    expect(second.songCount, 5);
    expect(second.coverSource, isNotNull);

    final split = album('Split Album');
    expect(split.albumArtist, 'Test Artist');
    expect(split.year, 2020);
    expect(split.songCount, 4);
    expect(split.coverSource, isNotNull);

    final solo = album('Solo EP');
    expect(solo.albumArtist, 'Other Artist');
    expect(solo.year, 2022);
    expect(solo.songCount, 5);
    expect(solo.coverSource, isNull);

    final artists = await database.select(database.localArtists).get();
    expect(artists, hasLength(2));

    db.LocalArtist artist(String name) =>
        artists.firstWhere((a) => a.artist == name);

    final testArtist = artist('Test Artist');
    expect(testArtist.songCount, 9);
    expect(testArtist.albumCount, 2);

    final otherArtist = artist('Other Artist');
    expect(otherArtist.songCount, 9);
    expect(otherArtist.albumCount, 2);
  });

  test(
    'FileSystemTreeSource skips hidden entries and half-written files',
    () async {
      final folder = Directory(p.join(temp.path, 'plain'));
      await File(p.join(folder.path, 'Artist', 'Album', '01 - Song.mp3'))
          .create(recursive: true);
      await File(p.join(folder.path, 'Artist', 'Album', 'cover.jpg')).create();
      await File(p.join(folder.path, '.hidden', 'secret.mp3'))
          .create(recursive: true);
      await File(p.join(folder.path, 'Artist', '.DS_Store')).create();
      await File(p.join(folder.path, 'Artist', 'Album', '01 - Song.mp3.tmp'))
          .create();

      final source = FileSystemTreeSource(folder.path);
      final entries = await source.list();

      expect(entries, hasLength(1));
      final entry = entries.single;
      expect(
        entry.relativePath,
        'Artist/Album/01 - Song.mp3',
        reason: 'one forward-slash form on every platform',
      );
      expect(entry.isTemporary, isFalse);
      // the real file, not a temp copy
      expect(
        (await source.materialize(entry)).path,
        File(p.join(folder.path, 'Artist', 'Album', '01 - Song.mp3')).path,
      );
      expect(
        entries.map((e) => e.relativePath),
        isNot(contains('.hidden/secret.mp3')),
      );
    },
  );

  test('a missing root throws so a scan never wipes the index', () async {
    final source = FileSystemTreeSource(p.join(temp.path, 'does-not-exist'));

    // An unmounted/removed folder must not look like an empty library: a
    // returned [] would let the scanner delete every indexed row. Signalling a
    // failure keeps the previous index intact until the folder is back.
    await expectLater(source.list(), throwsA(isA<FileSystemException>()));
  });

  test('treeSourceFor resolves the source for a stored folder', () {
    expect(treeSourceFor(null), isNull);
    expect(
      treeSourceFor('content://tree/x', saf: FakeSyncFolderSafClient({})),
      isA<SafTreeSource>(),
    );
    expect(treeSourceFor(music.path), isA<FileSystemTreeSource>());
    if (kIsWeb) {
      expect(treeSourceFor(music.path), isNull);
    }
  });

  test('scan preserves rows written after listingStartedAt while pruning older stale rows', () async {
    final listingStartedAt = DateTime(2025, 6, 1, 12, 0, 0);
    final beforeListing = listingStartedAt.subtract(const Duration(seconds: 5));
    final afterListing = listingStartedAt.add(const Duration(seconds: 5));

    await database
        .into(database.localSongsTable)
        .insert(
          db.LocalSongsTableCompanion.insert(
            uuid: 'uuid-older-stale',
            path: 'Artist/Album/01 - Stale.mp3',
            lastModified: beforeListing,
            scannedAt: beforeListing,
          ),
        );
    await database
        .into(database.localSongsTable)
        .insert(
          db.LocalSongsTableCompanion.insert(
            uuid: 'uuid-concurrent-write',
            path: 'Artist/Album/02 - Concurrent.mp3',
            serverSongId: const Value('srvA:s1'),
            lastModified: afterListing,
            scannedAt: afterListing,
          ),
        );

    final report = await scannerFor(null).scan(
      entries: const [],
      folderImages: const [],
      listingStartedAt: listingStartedAt,
    );

    expect(report.removed, 1);
    final remaining = await allRows();
    expect(remaining.map((r) => r.uuid), ['uuid-concurrent-write']);
  });

  test(
    'a scan with the worker isolate indexes the same library as inline',
    () async {
      final worker = ScanWorker();
      addTearDown(worker.dispose);
      final store = RecordingCoverStore();

      final report = await LocalLibraryScanner(
        database: database,
        source: FileSystemTreeSource(music.path),
        coverStore: store,
        worker: worker,
      ).scan();

      expect(report.indexed, 18);
      expect(report.unreadable, 2);
      expect(report.coversExtracted, 4);
      expect(store.covers, hasLength(4));

      final rows = await allRows();
      expect(rows, hasLength(20));
      final opening = await rowFor(openingPath);
      expect(opening.title, 'Opening Track');
      expect(opening.artist, 'Test Artist');
      expect(opening.album, 'First Album');
      expect(opening.trackNumber, 1);
      expect(opening.state, 'indexed');
      for (final path in [corruptPath, brokenPath]) {
        expect((await rowFor(path)).state, 'unreadable', reason: path);
      }
    },
  );

  test(
    'a cover-store failure keeps the row indexed, never unreadable',
    () async {
      final report = await LocalLibraryScanner(
        database: database,
        source: FileSystemTreeSource(music.path),
        coverStore: FailingCoverStore(),
      ).scan();

      expect(report.indexed, 18);
      expect(report.unreadable, 2);
      expect(report.coversExtracted, 0);

      final opening = await rowFor(openingPath);
      expect(opening.state, 'indexed');
      expect(opening.hasCover, isTrue);
      expect(opening.coverId, opening.uuid);
    },
  );

  test(
    'fingerprintOfIsolate matches the inline digest across the threshold',
    () async {
      LocalTreeEntry entry(int i) => LocalTreeEntry(
        relativePath: 'Artist ${i ~/ 100}/Album $i/track $i.mp3',
        documentUri: null,
        lastModified: DateTime.utc(2024, 1, 1).add(Duration(minutes: i)),
        size: 1000 + i,
        isTemporary: false,
      );

      final small = [for (var i = 0; i < 100; i++) entry(i)];
      expect(
        await LocalLibraryScanner.fingerprintOfIsolate(small),
        LocalLibraryScanner.fingerprintOf(small),
        reason: 'under the threshold stays inline and identical',
      );

      final large = [for (var i = 0; i < 600; i++) entry(i)];
      expect(
        await LocalLibraryScanner.fingerprintOfIsolate(large),
        LocalLibraryScanner.fingerprintOf(large),
        reason: 'over the threshold the isolate digest is byte-identical',
      );
    },
  );
}