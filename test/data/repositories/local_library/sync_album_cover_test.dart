/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart'
    show folderCoverIdFor;
import 'package:crossonic/data/repositories/local_library/sync_folder_target.dart';
import 'package:crossonic/data/repositories/local_library/sync_library_writer.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

const fixtureRoot = 'test/fixtures/local_library';

const albumDirectory = 'Test Artist/Second Album (2021)';

const fixtureFiles = {
  1: '01 - Alpha.mp3',
  2: '02 - Beta.ogg',
  3: '03 - Gamma.flac',
  4: '04 - Delta.opus',
  5: '05 - Epsilon.m4a',
};

/// A provider that answers every copy slowly, like the device provider whose
/// latency let two concurrent album syncs both decide to create the cover
/// before either document existed.
class _SlowSyncFolderSafClient extends FakeSyncFolderSafClient {
  @override
  Future<String> copyFileToTree({
    required String sourcePath,
    required String treeUri,
    required String displayName,
    String? existingDocUri,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 40));
    return super.copyFileToTree(
      sourcePath: sourcePath,
      treeUri: treeUri,
      displayName: displayName,
      existingDocUri: existingDocUri,
    );
  }
}

const fixturesByTrack = {
  1: 'Test Artist/Second Album (2021)/01 - Alpha.mp3',
  2: 'Test Artist/Second Album (2021)/02 - Beta.ogg',
  3: 'Test Artist/Second Album (2021)/03 - Gamma.flac',
  4: 'Test Artist/Second Album (2021)/04 - Delta.opus',
  5: 'Test Artist/Second Album (2021)/05 - Epsilon.m4a',
};

/// A [Song] as the server reports it for one of the fixture tracks.
Song songFor(int track) {
  const titles = {1: 'Alpha', 2: 'Beta', 3: 'Gamma', 4: 'Delta', 5: 'Epsilon'};
  const suffixes = {1: 'mp3', 2: 'ogg', 3: 'flac', 4: 'opus', 5: 'm4a'};
  return Song(
    id: 'server-song-$track',
    coverId: 'cover-$track',
    title: titles[track]!,
    displayArtist: 'Test Artist',
    artists: const [(id: 'artist-1', name: 'Test Artist')],
    album: const (id: 'album-1', name: 'Second Album'),
    genres: const ['Electronic'],
    duration: null,
    bpm: null,
    trackNr: track,
    discNr: 1,
    trackGain: null,
    albumGain: null,
    fallbackGain: null,
    originalDate: null,
    releaseDate: Date(year: 2021),
    contentType: null,
    sampleRate: null,
    bitDepth: null,
    bitRate: null,
    suffix: suffixes[track],
  );
}

/// A single-colour PNG; a different [red] produces different art.
List<int> pngOf({required int red}) {
  final image = img.Image(width: 4, height: 4)
    ..clear(img.ColorRgb8(red, 20, 30));
  return img.encodePng(image);
}

/// A [SyncFolderTarget] that records every relative path it writes.
class CountingFolder implements SyncFolderTarget {
  CountingFolder(this.inner);

  final SyncFolderTarget inner;
  final List<String> writes = [];

  @override
  bool get storesContentUri => inner.storesContentUri;

  @override
  Future<SyncFolderFile> writeFile(
    String relativePath,
    File source, {
    String? existingLocation,
  }) {
    writes.add(relativePath);
    return inner.writeFile(
      relativePath,
      source,
      existingLocation: existingLocation,
    );
  }

  @override
  Future<List<SyncFolderFile>> listFiles() => inner.listFiles();

  @override
  Future<SyncFolderFile?> fileAt(String relativePath) =>
      inner.fileAt(relativePath);

  @override
  Future<void> delete(String location) => inner.delete(location);

  @override
  Future<MaterializedSyncFile> materialize(String location) =>
      inner.materialize(location);
}

bool isJpeg(List<int> bytes) =>
    bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;

/// An in-memory SAF tree that behaves like a provider: it creates directories
/// on demand and assigns its own document URIs, so a caller that assumed the
/// display name instead of reading the result back would store a wrong value.
class FakeSyncFolderSafClient implements SyncFolderSafClient {
  static const root = 'content://tree/music';

  final Set<String> directories = {};
  final Map<String, String> fileUriByPath = {};
  final Map<String, List<int>> bytesByUri = {};
  int _nextId = 1;

  @override
  Future<String> ensureDirectory({
    required String treeUri,
    required String relativePath,
  }) async {
    directories.add(relativePath);
    return '$root/dir/${Uri.encodeComponent(relativePath)}';
  }

  @override
  Future<String> copyFileToTree({
    required String sourcePath,
    required String treeUri,
    required String displayName,
    String? existingDocUri,
  }) async {
    final directory = _directoryOf(treeUri);
    final bytes = File(sourcePath).readAsBytesSync();
    if (existingDocUri != null && bytesByUri.containsKey(existingDocUri)) {
      final relativePath = directory.isEmpty
          ? displayName
          : '$directory/$displayName';
      bytesByUri[existingDocUri] = bytes;
      fileUriByPath[relativePath] = existingDocUri;
      return existingDocUri;
    }
    // A provider answers a create whose display name is already taken in the
    // directory with a disambiguated name (`cover.jpg (1)`), not a replace —
    // the duplicate the device run hit when two syncs created the cover.
    final prefix = directory.isEmpty ? '' : '$directory/';
    final taken = fileUriByPath.keys
        .where((path) => path.startsWith(prefix))
        .map((path) => path.substring(prefix.length))
        .where((name) => !name.contains('/'))
        .toSet();
    var name = displayName;
    for (var suffix = 1; taken.contains(name); suffix++) {
      name = '$displayName ($suffix)';
    }
    final relativePath = directory.isEmpty ? name : '$directory/$name';
    final uri = 'content://doc/${_nextId++}';
    fileUriByPath[relativePath] = uri;
    bytesByUri[uri] = bytes;
    return uri;
  }

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async {
    return fileUriByPath.entries
        .map(
          (entry) => SafTreeEntry(
            relativePath: entry.key,
            documentUri: entry.value,
            lastModified: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
            size: bytesByUri[entry.value]?.length ?? 0,
          ),
        )
        .toList();
  }

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async {
    final bytes = bytesByUri[sourceDocUri];
    if (bytes == null) throw StateError('missing $sourceDocUri');
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  }

  @override
  Future<bool> deleteDocument(String documentUri) async {
    bytesByUri.remove(documentUri);
    fileUriByPath.removeWhere((_, uri) => uri == documentUri);
    return true;
  }

  @override
  Future<String> copyDocumentToTree({
    required String sourceDocUri,
    required String destTreeUri,
    required String displayName,
    String? existingDocUri,
  }) async => throw UnimplementedError();

  @override
  Future<Map<String, String>> listChildren(String treeUri) async => const {};

  @override
  Future<String?> pickDirectory({String? initialUri}) async => null;

  @override
  Future<Result<void>> validateTreeUri(String treeUri) async =>
      const Result.ok(null);

  String _directoryOf(String treeUri) {
    const prefix = '$root/dir/';
    if (!treeUri.startsWith(prefix)) return '';
    return Uri.decodeComponent(treeUri.substring(prefix.length));
  }
}

void main() {
  late Directory root;
  late db.Database database;
  late FileSystemSyncFolder folder;

  File fixture(int track) => File(p.join(fixtureRoot, fixturesByTrack[track]!));

  /// Copies a fixture into [directory] (default: the test temp dir).
  File copiedFixture(int track, {Directory? directory}) {
    final target = File(
      p.join((directory ?? root).path, 'source-${fixtureFiles[track]}'),
    );
    target.parent.createSync(recursive: true);
    fixture(track).copySync(target.path);
    return target;
  }

  File coverFile(Directory tempRoot) =>
      File(p.join(tempRoot.path, albumDirectory, 'cover.jpg'));

  setUp(() {
    root = Directory.systemTemp.createTempSync('sync_cover_test');
    database = db.Database(NativeDatabase.memory());
    folder = FileSystemSyncFolder(root.path);
  });

  tearDown(() async {
    await database.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  group('album folder cover', () {
    test('writes one cover.jpg per album directory and does not rewrite it on '
        'a re-sync', () async {
      final counting = CountingFolder(folder);
      final writer = SyncLibraryWriter(
        database: database,
        folder: counting,
        coverBytes: (_) async => pngOf(red: 200),
      );

      for (var track = 1; track <= 3; track++) {
        await writer.writeSong(
          songFor(track),
          copiedFixture(track),
          extension: p.extension(fixtureFiles[track]!),
        );
      }

      final covers = counting.writes
          .where((w) => w.endsWith('/cover.jpg'))
          .toList();
      expect(covers, hasLength(1));
      expect(covers.single, '$albumDirectory/cover.jpg');

      final cover = coverFile(root);
      expect(cover.existsSync(), isTrue);
      expect(isJpeg(cover.readAsBytesSync()), isTrue);

      final onDisk = Directory(p.join(root.path, albumDirectory))
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => p.basename(file.path) == 'cover.jpg')
          .toList();
      expect(onDisk, hasLength(1));

      final rows = await database.select(database.syncAlbumCoversTable).get();
      expect(rows, hasLength(1));
      expect(rows.single.directory, albumDirectory);
      expect(rows.single.coverHash, hasLength(64));

      final before = cover.readAsBytesSync();
      await writer.writeSong(
        songFor(1),
        copiedFixture(1, directory: Directory(p.join(root.path, 'tmp'))),
        extension: '.mp3',
      );
      expect(
        counting.writes.where((w) => w.endsWith('/cover.jpg')),
        hasLength(1),
      );
      expect(cover.readAsBytesSync(), before);
    });

    test('rewrites the cover when the album art changed', () async {
      var art = pngOf(red: 10);
      final counting = CountingFolder(folder);
      final writer = SyncLibraryWriter(
        database: database,
        folder: counting,
        coverBytes: (_) async => art,
      );

      await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');
      final first = coverFile(root).readAsBytesSync();

      art = pngOf(red: 250);
      await writer.writeSong(
        songFor(1),
        copiedFixture(1, directory: Directory(p.join(root.path, 'tmp'))),
        extension: '.mp3',
      );
      final second = coverFile(root).readAsBytesSync();

      expect(second, isNot(first));
      expect(
        counting.writes.where((w) => w.endsWith('/cover.jpg')),
        hasLength(2),
      );
    });

    test("leaves the user's own differing cover.jpg untouched", () async {
      final userCover = coverFile(root);
      userCover.parent.createSync(recursive: true);
      final userBytes = pngOf(red: 77);
      userCover.writeAsBytesSync(userBytes);

      final counting = CountingFolder(folder);
      final writer = SyncLibraryWriter(
        database: database,
        folder: counting,
        coverBytes: (_) async => pngOf(red: 200),
      );

      await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');

      expect(userCover.readAsBytesSync(), userBytes);
      expect(
        await database.select(database.syncAlbumCoversTable).get(),
        isEmpty,
      );
      expect(counting.writes.where((w) => w.endsWith('/cover.jpg')), isEmpty);
    });

    test('falls back to the embedded art of the file being written', () async {
      final counting = CountingFolder(folder);
      final writer = SyncLibraryWriter(database: database, folder: counting);

      await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');

      final cover = coverFile(root);
      expect(cover.existsSync(), isTrue);
      expect(isJpeg(cover.readAsBytesSync()), isTrue);
    });

    test(
      'writes no cover when the source has neither server nor embedded art',
      () async {
        final counting = CountingFolder(folder);
        final writer = SyncLibraryWriter(database: database, folder: counting);

        await writer.writeSong(songFor(2), copiedFixture(2), extension: '.ogg');

        expect(coverFile(root).existsSync(), isFalse);
        expect(counting.writes.where((w) => w.endsWith('/cover.jpg')), isEmpty);
        expect(
          await database.select(database.syncAlbumCoversTable).get(),
          isEmpty,
        );
      },
    );

    test(
      'writes the cover through a SAF tree with the assigned location',
      () async {
        final saf = FakeSyncFolderSafClient();
        final safFolder = SafSyncFolder(
          saf,
          FakeSyncFolderSafClient.root,
          tempDirectory: () async => root,
        );
        final writer = SyncLibraryWriter(
          database: database,
          folder: safFolder,
          coverBytes: (_) async => pngOf(red: 5),
        );

        await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');

        const coverPath = '$albumDirectory/cover.jpg';
        expect(saf.fileUriByPath.keys, contains(coverPath));
        final uri = saf.fileUriByPath[coverPath]!;
        expect(isJpeg(saf.bytesByUri[uri]!), isTrue);
      },
    );

    test(
      'concurrent album syncs leave exactly one cover.jpg, never a '
      'collision-renamed duplicate',
      () async {
        // Production finalizes one song at a time through its own writer, so
        // two songs of one album can sync concurrently and each decide to
        // create the folder cover; the provider then answers the second create
        // with `cover.jpg (1)` instead of one deterministic file.
        final saf = _SlowSyncFolderSafClient();
        final safFolder = SafSyncFolder(
          saf,
          FakeSyncFolderSafClient.root,
          tempDirectory: () async => root,
        );
        SyncLibraryWriter writerFor(int track) => SyncLibraryWriter(
          database: database,
          folder: safFolder,
          coverBytes: (_) async => pngOf(red: 200),
        );

        await Future.wait([
          writerFor(1).writeSong(
            songFor(1),
            copiedFixture(1),
            extension: '.mp3',
          ),
          writerFor(2).writeSong(
            songFor(2),
            copiedFixture(2),
            extension: '.ogg',
          ),
        ]);

        // Exactly one cover-like document in the album directory, named
        // `cover.jpg`: a collision-renamed duplicate (`cover.jpg (1)`) is the
        // bug, whatever suffix shape the provider gives it.
        final coverDocs = saf.fileUriByPath.keys
            .where(
              (path) =>
                  p.posix.dirname(path) == albumDirectory &&
                  p.posix.basename(path).startsWith('cover'),
            )
            .toList();
        expect(coverDocs, ['$albumDirectory/cover.jpg']);
        final uri = saf.fileUriByPath[coverDocs.single]!;
        expect(isJpeg(saf.bytesByUri[uri]!), isTrue);

        final rows = await database.select(database.syncAlbumCoversTable).get();
        expect(rows, hasLength(1));
        expect(rows.single.directory, albumDirectory);
      },
    );

    test(
      'records the album art on the written row and its album siblings',
      () async {
        // a sibling row from an earlier sync, claiming no art
        await database
            .into(database.localSongsTable)
            .insert(
              db.LocalSongsTableCompanion.insert(
                uuid: 'sibling-uuid',
                path: '$albumDirectory/00 - Earlier.mp3',
                album: const Value('Second Album'),
                albumArtist: const Value('Test Artist'),
                state: const Value('indexed'),
                lastModified: DateTime.now(),
                scannedAt: DateTime.now(),
              ),
            );

        final writer = SyncLibraryWriter(
          database: database,
          folder: folder,
          coverBytes: (_) async => pngOf(red: 200),
        );
        await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');

        final expectedId = folderCoverIdFor(albumDirectory);
        final written =
            await (database.select(
                  database.localSongsTable,
                )..where((t) => t.serverSongId.equals('server-song-1')))
                .getSingle();
        expect(written.hasCover, isTrue);
        expect(written.coverId, expectedId);

        final sibling =
            await (database.select(
                  database.localSongsTable,
                )..where((t) => t.uuid.equals('sibling-uuid')))
                .getSingle();
        expect(sibling.hasCover, isTrue);
        expect(sibling.coverId, expectedId);
      },
    );

    test(
      "records the user's own cover on the row without replacing it",
      () async {
        final userCover = coverFile(root);
        userCover.parent.createSync(recursive: true);
        final userBytes = pngOf(red: 77);
        userCover.writeAsBytesSync(userBytes);

        final writer = SyncLibraryWriter(
          database: database,
          folder: folder,
          coverBytes: (_) async => pngOf(red: 200),
        );
        await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');

        expect(userCover.readAsBytesSync(), userBytes);
        final row =
            await (database.select(
                  database.localSongsTable,
                )..where((t) => t.serverSongId.equals('server-song-1')))
                .getSingle();
        expect(row.hasCover, isTrue);
        expect(row.coverId, folderCoverIdFor(albumDirectory));
      },
    );

    test('leaves the row without a cover id when no art exists', () async {
      final writer = SyncLibraryWriter(database: database, folder: folder);
      await writer.writeSong(songFor(2), copiedFixture(2), extension: '.ogg');

      final row =
          await (database.select(
                database.localSongsTable,
              )..where((t) => t.serverSongId.equals('server-song-2')))
              .getSingle();
      expect(row.hasCover, isFalse);
      expect(row.coverId, isNull);
    });
  });
}
