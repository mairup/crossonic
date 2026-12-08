/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/sync_folder_target.dart';
import 'package:crossonic/data/repositories/local_library/sync_library_writer.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const fixtureRoot = 'test/fixtures/local_library';

const fixtureFiles = {
  1: '01 - Alpha.mp3',
  2: '02 - Beta.ogg',
  3: '03 - Gamma.flac',
  4: '04 - Delta.opus',
  5: '05 - Epsilon.m4a',
};

const fixturesByTrack = {
  1: 'Test Artist/Second Album (2021)/01 - Alpha.mp3',
  2: 'Test Artist/Second Album (2021)/02 - Beta.ogg',
  3: 'Test Artist/Second Album (2021)/03 - Gamma.flac',
  4: 'Test Artist/Second Album (2021)/04 - Delta.opus',
  5: 'Test Artist/Second Album (2021)/05 - Epsilon.m4a',
};

/// A [Song] as the server reports it for one of the fixture tracks.
Song songFor(int track, {String? id, String? title}) {
  const titles = {1: 'Alpha', 2: 'Beta', 3: 'Gamma', 4: 'Delta', 5: 'Epsilon'};
  const suffixes = {1: 'mp3', 2: 'ogg', 3: 'flac', 4: 'opus', 5: 'm4a'};
  return Song(
    id: id ?? 'server-song-$track',
    coverId: '',
    title: title ?? titles[track]!,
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
    final relativePath = directory.isEmpty
        ? displayName
        : '$directory/$displayName';
    final bytes = File(sourcePath).readAsBytesSync();
    if (existingDocUri != null && bytesByUri.containsKey(existingDocUri)) {
      bytesByUri[existingDocUri] = bytes;
      fileUriByPath[relativePath] = existingDocUri;
      return existingDocUri;
    }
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
  late AudioMetadataTagReader reader;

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

  setUp(() {
    root = Directory.systemTemp.createTempSync('sync_writer_test');
    database = db.Database(NativeDatabase.memory());
    folder = FileSystemSyncFolder(root.path);
    reader = const AudioMetadataTagReader();
  });

  tearDown(() async {
    await database.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  group('SyncLibraryWriter', () {
    test(
      'writes a fixture album into the layout with tags and mapping rows',
      () async {
        final writer = SyncLibraryWriter(database: database, folder: folder);
        final uuids = <String>{};
        for (var track = 1; track <= 5; track++) {
          final source = copiedFixture(track);
          final result = await writer.writeSong(
            songFor(track),
            source,
            extension: p.extension(fixtureFiles[track]!),
          );
          expect(
            result.relativePath,
            'Test Artist/Second Album (2021)/${fixtureFiles[track]}',
          );
          uuids.add(result.uuid);
        }

        // the files landed at the human-first paths
        for (final relative in fixturesByTrack.values) {
          expect(
            File(p.join(root.path, relative)).existsSync(),
            isTrue,
            reason: relative,
          );
          final tags = reader.read(File(p.join(root.path, relative)));
          expect(tags.album, 'Second Album');
          expect(tags.artist, 'Test Artist');
          // mp4 has no album-artist atom the reader maps
          if (!relative.endsWith('.m4a')) {
            expect(tags.albumArtist, 'Test Artist');
          }
          expect(tags.trackNumber, isNotNull);
        }

        final rows = await database.select(database.localSongsTable).get();
        expect(rows, hasLength(5));
        expect(rows.map((row) => row.serverSongId).toSet(), {
          for (var track = 1; track <= 5; track++) 'server-song-$track',
        });
        expect(rows.map((row) => row.uuid).toSet(), hasLength(5));
        expect(uuids, hasLength(5));
        for (final row in rows) {
          expect(
            row.contentUri,
            isNull,
            reason: 'filesystem has no content uri',
          );
          expect(row.state, 'indexed');
          expect(row.codec, isNotNull);
        }

        // re-writing one song reuses its row and uuid
        final before = rows.firstWhere(
          (row) => row.serverSongId == 'server-song-3',
        );
        final again = await writer.writeSong(
          songFor(3),
          copiedFixture(3, directory: Directory(p.join(root.path, 'tmp'))),
          extension: '.flac',
        );
        expect(again.uuid, before.uuid);
        expect(
          await database.select(database.localSongsTable).get(),
          hasLength(5),
        );
      },
    );

    test(
      'records the folder provenance when a server song lands in the folder',
      () async {
        final writer = SyncLibraryWriter(
          database: database,
          folder: folder,
          folderRoot: root.path,
        );
        await writer.writeSong(
          songFor(1, id: 'srvA:raw1'),
          copiedFixture(1),
          extension: '.mp3',
        );

        final repo = FolderProvenanceRepository(database: database);
        expect(await repo.serverForFolder(root.path), 'srvA');
      },
    );

    test(
      'records no provenance without a folder root or for an unscoped song',
      () async {
        final plain = SyncLibraryWriter(database: database, folder: folder);
        await plain.writeSong(
          songFor(1, id: 'srvA:raw1'),
          copiedFixture(1),
          extension: '.mp3',
        );
        expect(
          await database.select(database.folderProvenanceTable).get(),
          isEmpty,
          reason: 'no folder root: the binding has nothing to point at',
        );

        final rooted = SyncLibraryWriter(
          database: database,
          folder: folder,
          folderRoot: root.path,
        );
        // 'server-song-1' has no server scope: it is not a server download
        await rooted.writeSong(
          songFor(1),
          copiedFixture(1, directory: Directory(p.join(root.path, 'b'))),
          extension: '.mp3',
        );
        expect(
          await database.select(database.folderProvenanceTable).get(),
          isEmpty,
          reason: 'an unscoped song id binds no server',
        );
      },
    );

    test(
      'reads back the SAF-assigned URI instead of assuming the name',
      () async {
        final saf = FakeSyncFolderSafClient();
        final safFolder = SafSyncFolder(
          saf,
          FakeSyncFolderSafClient.root,
          tempDirectory: () async => root,
        );
        final writer = SyncLibraryWriter(database: database, folder: safFolder);

        final result = await writer.writeSong(
          songFor(1),
          copiedFixture(1),
          extension: '.mp3',
        );

        expect(saf.directories, contains('Test Artist/Second Album (2021)'));
        expect(result.location, startsWith('content://doc/'));
        final row =
            (await database.select(database.localSongsTable).get()).single;
        expect(row.contentUri, result.location);
        expect(row.path, 'Test Artist/Second Album (2021)/01 - Alpha.mp3');
        expect(row.serverSongId, 'server-song-1');
      },
    );

    test(
      'a library rescan keeps the mapping rows and their identity',
      () async {
        final sources = Directory.systemTemp.createTempSync('writer_sources');
        addTearDown(() => sources.deleteSync(recursive: true));
        final writer = SyncLibraryWriter(database: database, folder: folder);
        final written = <String, String>{};
        for (var track = 1; track <= 3; track++) {
          final result = await writer.writeSong(
            songFor(track),
            copiedFixture(track, directory: sources),
            extension: p.extension(fixtureFiles[track]!),
          );
          written['server-song-$track'] = result.uuid;
        }

        final scanner = LocalLibraryScanner(
          database: database,
          source: FileSystemTreeSource(root.path),
        );
        await scanner.scan();

        final rows = await database.select(database.localSongsTable).get();
        expect(rows, hasLength(3));
        for (final row in rows) {
          expect(row.serverSongId, isNotNull);
          expect(written[row.serverSongId], row.uuid);
          expect(row.state, 'indexed');
        }
      },
    );

    test(
      'updating metadata reuses uuid and removes the previous file',
      () async {
        final sources = Directory.systemTemp.createTempSync('writer_rename');
        addTearDown(() => sources.deleteSync(recursive: true));
        final writer = SyncLibraryWriter(database: database, folder: folder);

        final first = await writer.writeSong(
          songFor(1),
          copiedFixture(1, directory: sources),
          extension: '.mp3',
        );
        final second = await writer.writeSong(
          songFor(1, title: 'Alpha Remix'),
          copiedFixture(1, directory: sources),
          extension: '.mp3',
        );

        expect(second.uuid, first.uuid);
        expect(
          second.relativePath,
          'Test Artist/Second Album (2021)/01 - Alpha Remix.mp3',
        );
        expect(
          File(p.join(root.path, first.relativePath)).existsSync(),
          isFalse,
        );
        expect(
          File(p.join(root.path, second.relativePath)).existsSync(),
          isTrue,
        );
        final rows = await database.select(database.localSongsTable).get();
        expect(rows, hasLength(1));
        expect(rows.single.path, second.relativePath);
      },
    );

    test(
      'disambiguates path collisions between distinct songs with matching tags',
      () async {
        final sources = Directory.systemTemp.createTempSync('writer_collide');
        addTearDown(() => sources.deleteSync(recursive: true));
        final writer = SyncLibraryWriter(database: database, folder: folder);

        final first = await writer.writeSong(
          songFor(1, id: 'srvA:s1'),
          copiedFixture(1, directory: sources),
          extension: '.mp3',
        );
        final second = await writer.writeSong(
          songFor(1, id: 'srvB:s1'),
          copiedFixture(1, directory: sources),
          extension: '.mp3',
        );

        expect(first.uuid, isNot(second.uuid));
        expect(
          first.relativePath,
          'Test Artist/Second Album (2021)/01 - Alpha.mp3',
        );
        expect(
          second.relativePath,
          matches(
            r'^Test Artist/Second Album \(2021\)/01 - Alpha \[[0-9a-f]{6}\]\.mp3$',
          ),
        );
        expect(
          File(p.join(root.path, first.relativePath)).existsSync(),
          isTrue,
        );
        expect(
          File(p.join(root.path, second.relativePath)).existsSync(),
          isTrue,
        );
        final rows = await database.select(database.localSongsTable).get();
        expect(rows, hasLength(2));
        expect(rows.map((r) => r.serverSongId).toSet(), {'srvA:s1', 'srvB:s1'});
      },
    );
  });

  group('SyncLibraryMigrator', () {
    test(
      'moves id-named files into the layout and updates the mapping',
      () async {
        // the old build stored each download flat as the bare song id
        final legacyOne = File(p.join(root.path, 'server-song-1'))
          ..writeAsBytesSync(fixture(1).readAsBytesSync());
        final legacyTwo = File(p.join(root.path, 'server-song-2'))
          ..writeAsBytesSync(fixture(2).readAsBytesSync());

        final migrator = SyncLibraryMigrator(
          database: database,
          folder: folder,
          resolveSong: (id) async {
            if (id == 'server-song-1') return songFor(1);
            if (id == 'server-song-2') return songFor(2);
            return null;
          },
        );

        final report = await migrator.migrate([
          'server-song-1',
          'server-song-2',
        ]);
        expect(report.migrated, 2);
        expect(report.failed, 0);
        expect(legacyOne.existsSync(), isFalse);
        expect(legacyTwo.existsSync(), isFalse);

        final one = File(
          p.join(root.path, 'Test Artist/Second Album (2021)/01 - Alpha.mp3'),
        );
        final two = File(
          p.join(root.path, 'Test Artist/Second Album (2021)/02 - Beta.ogg'),
        );
        expect(one.existsSync(), isTrue);
        expect(two.existsSync(), isTrue);
        expect(reader.read(one).title, 'Alpha');
        expect(reader.read(two).title, 'Beta');

        final rows = await database.select(database.localSongsTable).get();
        expect(rows.map((row) => row.serverSongId).toSet(), {
          'server-song-1',
          'server-song-2',
        });
      },
    );

    test('leaves a legacy file it cannot name in place', () async {
      File(p.join(root.path, 'server-song-9'))
          .writeAsBytesSync(fixture(1).readAsBytesSync());
      final migrator = SyncLibraryMigrator(
        database: database,
        folder: folder,
        resolveSong: (_) async => null,
      );
      final report = await migrator.migrate(['server-song-9']);
      expect(report.failed, 1);
      expect(File(p.join(root.path, 'server-song-9')).existsSync(), isTrue);
    });

    test(
      'skips songs already mapped to an existing nested layout file',
      () async {
        final sources = Directory.systemTemp.createTempSync('migrator_nested');
        addTearDown(() => sources.deleteSync(recursive: true));
        final writer = SyncLibraryWriter(database: database, folder: folder);
        final written = await writer.writeSong(
          songFor(1, id: 'srvA:s1'),
          copiedFixture(1, directory: sources),
          extension: '.mp3',
        );

        final migrator = SyncLibraryMigrator(
          database: database,
          folder: folder,
          resolveSong: (_) async => throw StateError('should skip'),
        );
        final report = await migrator.migrate(['srvA:s1']);

        expect(report.migrated, 0);
        expect(report.skipped, 1);
        expect(report.failed, 0);
        expect(
          File(p.join(root.path, written.relativePath)).existsSync(),
          isTrue,
        );
      },
    );

    test('migrates percent-encoded scoped flat filenames', () async {
      final flatName = safeFlatFilename('srvA:song1');
      expect(flatName, 'srvA%3Asong1');
      final legacy = File(p.join(root.path, flatName))
        ..writeAsBytesSync(fixture(1).readAsBytesSync());

      final migrator = SyncLibraryMigrator(
        database: database,
        folder: folder,
        resolveSong: (id) async =>
            id == 'srvA:song1' ? songFor(1, id: id) : null,
      );
      final report = await migrator.migrate(['srvA:song1']);

      expect(report.migrated, 1);
      expect(report.failed, 0);
      expect(legacy.existsSync(), isFalse);
      final target = File(
        p.join(root.path, 'Test Artist/Second Album (2021)/01 - Alpha.mp3'),
      );
      expect(target.existsSync(), isTrue);
      final rows = await database.select(database.localSongsTable).get();
      expect(rows.single.serverSongId, 'srvA:song1');
    });

    test(
      'migrates unique raw id flat file but leaves ambiguous raw id in place',
      () async {
        final uniqueRaw = File(p.join(root.path, 'unique-raw'))
          ..writeAsBytesSync(fixture(1).readAsBytesSync());
        final ambiguousRaw = File(p.join(root.path, 'shared-raw'))
          ..writeAsBytesSync(fixture(2).readAsBytesSync());

        final migrator = SyncLibraryMigrator(
          database: database,
          folder: folder,
          resolveSong: (id) async {
            if (id == 'srvA:unique-raw') return songFor(1, id: id);
            if (id == 'srvA:shared-raw') return songFor(2, id: id);
            if (id == 'srvB:shared-raw') return songFor(2, id: id);
            return null;
          },
        );

        final report = await migrator.migrate([
          'srvA:unique-raw',
          'srvA:shared-raw',
          'srvB:shared-raw',
        ]);

        expect(report.migrated, 1);
        expect(report.skipped, 2);
        expect(report.failed, 0);
        expect(uniqueRaw.existsSync(), isFalse);
        expect(ambiguousRaw.existsSync(), isTrue);
        final rows = await database.select(database.localSongsTable).get();
        expect(rows.single.serverSongId, 'srvA:unique-raw');
      },
    );
  });

  group('SyncLibraryCleanup', () {
    test(
      'drops a row whose file vanished so the song is fetched again',
      () async {
        final writer = SyncLibraryWriter(database: database, folder: folder);
        await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');
        final written = File(
          p.join(root.path, 'Test Artist/Second Album (2021)/01 - Alpha.mp3'),
        );
        written.deleteSync();

        final cleanup = SyncLibraryCleanup(
          database: database,
          folder: folder,
          resolveSong: (id) async => id == 'server-song-1' ? songFor(1) : null,
        );
        final report = await cleanup.cleanup(['server-song-1']);
        expect(report.deletedRows, 1);
        expect(await database.select(database.localSongsTable).get(), isEmpty);
      },
    );

    test('deletes app-owned orphans and leaves the user files alone', () async {
      final writer = SyncLibraryWriter(database: database, folder: folder);
      await writer.writeSong(songFor(1), copiedFixture(1), extension: '.mp3');

      final orphan = File(
        p.join(root.path, 'Test Artist/Second Album (2021)/09 - Orphan.mp3'),
      );
      orphan.parent.createSync(recursive: true);
      fixture(1).copySync(orphan.path);
      final userFile = File(p.join(root.path, 'notes.txt'))
        ..writeAsStringSync('mine');

      final cleanup = SyncLibraryCleanup(
        database: database,
        folder: folder,
        resolveSong: (id) async => id == 'server-song-1' ? songFor(1) : null,
      );
      final report = await cleanup.cleanup(['server-song-1']);
      expect(report.deletedFiles, 1);
      expect(orphan.existsSync(), isFalse);
      expect(userFile.existsSync(), isTrue);
      expect(
        await database.select(database.localSongsTable).get(),
        hasLength(1),
      );
    });

    test('deletes percent-encoded flat orphans without touching kept or user files', () async {
      final sources = Directory.systemTemp.createTempSync('cleanup_flat');
      addTearDown(() => sources.deleteSync(recursive: true));
      final writer = SyncLibraryWriter(database: database, folder: folder);
      final kept = await writer.writeSong(
        songFor(1, id: 'srvA:kept'),
        copiedFixture(1, directory: sources),
        extension: '.mp3',
      );

      final flatOrphan = File(
        p.join(root.path, safeFlatFilename('srvA:orphan')),
      )..writeAsBytesSync(fixture(1).readAsBytesSync());
      final userFile = File(p.join(root.path, 'notes.txt'))
        ..writeAsStringSync('mine');

      final cleanup = SyncLibraryCleanup(
        database: database,
        folder: folder,
        resolveSong: (id) async =>
            id == 'srvA:kept' ? songFor(1, id: id) : null,
      );
      final report = await cleanup.cleanup(['srvA:kept', 'srvA:orphan']);

      expect(report.deletedFiles, 1);
      expect(flatOrphan.existsSync(), isFalse);
      expect(File(p.join(root.path, kept.relativePath)).existsSync(), isTrue);
      expect(userFile.existsSync(), isTrue);
    });
  });

  test('detectAudioExtension reads the container header', () {
    for (final entry in fixturesByTrack.entries) {
      final source = File(p.join(fixtureRoot, entry.value));
      expect(
        detectAudioExtension(source),
        p.extension(entry.value),
        reason: entry.value,
      );
    }
  });
}
