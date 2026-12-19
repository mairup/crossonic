/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/playlist/sync_store.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _mp3Fixture =
    'test/fixtures/local_library/Test Artist/Second Album (2021)/'
    '01 - Alpha.mp3';
const _flacFixture =
    'test/fixtures/local_library/Test Artist/Second Album (2021)/'
    '03 - Gamma.flac';
const _brokenFlacFixture =
    'test/fixtures/local_library/Other Artist/Solo EP (2022)/'
    '04 - Broken.flac';

Song _song(String id) => Song(
  id: id,
  coverId: 'cov-1',
  title: 'Synced Track',
  displayArtist: 'Synced Artist',
  artists: const [(id: 'a1', name: 'Synced Artist')],
  album: (id: 'al1', name: 'Synced Album'),
  genres: const ['Electronic'],
  duration: const Duration(seconds: 180),
  bpm: null,
  trackNr: 2,
  discNr: 1,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: Date(year: 2025),
  contentType: 'audio/mpeg',
  sampleRate: null,
  bitDepth: null,
  bitRate: 320,
  suffix: 'mp3',
);

List<String> _fileNames(Directory dir) =>
    dir.listSync().whereType<File>().map((e) => p.basename(e.path)).toList()
      ..sort();

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('sync_store_edge_test');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test(
    'filenames are flat lowercase sha256 hex with no subdirectories',
    () async {
      expect(
        syncHashFor('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      final dir = p.join(temp.path, hiddenSyncDirName);

      final outPath = await writeAtomicSyncedFile(
        dir: dir,
        songId: 'abc',
        source: File(_mp3Fixture),
      );

      expect(p.dirname(outPath), dir);
      expect(p.basename(outPath), matches(RegExp(r'^[0-9a-f]{64}\.mp3$')));
      expect(p.basename(outPath), '${syncHashFor('abc')}.mp3');
      expect(Directory(dir).listSync().whereType<Directory>(), isEmpty);
    },
  );

  test('.nomedia exists after first write and is not recreated', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);

    await writeAtomicSyncedFile(
      dir: dir,
      songId: 'first',
      source: File(_mp3Fixture),
    );
    final nomedia = File(p.join(dir, nomediaFileName));
    expect(nomedia.existsSync(), isTrue);

    // A sentinel proves an existing marker is neither overwritten nor
    // duplicated by later writes or explicit setup calls.
    nomedia.writeAsBytesSync(const [0x42, 0x43]);
    await ensureHiddenSyncDir(dir);
    ensureHiddenSyncDirSync(dir);
    await writeAtomicSyncedFile(
      dir: dir,
      songId: 'second',
      source: File(_flacFixture),
    );

    expect(nomedia.readAsBytesSync(), const [0x42, 0x43]);
    expect(
      Directory(dir)
          .listSync()
          .where((e) => p.basename(e.path) == nomediaFileName)
          .length,
      1,
    );
  });

  test(
    'writing a different extension removes the stale-extension file',
    () async {
      final dir = p.join(temp.path, hiddenSyncDirName);
      final songId = 'srv1:quality-change';

      final mp3Path = await writeAtomicSyncedFile(
        dir: dir,
        songId: songId,
        source: File(_mp3Fixture),
      );
      expect(p.extension(mp3Path), '.mp3');
      expect(File(mp3Path).existsSync(), isTrue);

      final flacPath = await writeAtomicSyncedFile(
        dir: dir,
        songId: songId,
        source: File(_flacFixture),
      );
      expect(p.extension(flacPath), '.flac');
      expect(File(flacPath).existsSync(), isTrue);
      expect(File(mp3Path).existsSync(), isFalse);
      expect(
        _fileNames(Directory(dir)),
        unorderedEquals([nomediaFileName, '${syncHashFor(songId)}.flac']),
      );
    },
  );

  test('a corrupt untaggable source falls back to the raw bytes', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    final source = File(_brokenFlacFixture);
    final raw = source.readAsBytesSync();
    final song = _song('srv1:broken');

    final outPath = await writeAtomicSyncedFile(
      dir: dir,
      songId: song.id,
      source: source,
      song: song,
    );

    expect(p.extension(outPath), '.flac');
    expect(File(outPath).readAsBytesSync(), raw);
  });

  test('no .part or temp leftovers remain after a successful write', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    final songId = 'srv1:clean';

    final outPath = await writeAtomicSyncedFile(
      dir: dir,
      songId: songId,
      source: File(_mp3Fixture),
      song: _song(songId),
    );

    final names = _fileNames(Directory(dir));
    expect(names, unorderedEquals([nomediaFileName, p.basename(outPath)]));
    expect(
      names.where((n) => n.endsWith('.part') || n.endsWith('.tmp')),
      isEmpty,
    );
  });

  test('no .part or temp leftovers remain after a failed write', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    await ensureHiddenSyncDir(dir);
    final songId = 'srv1:fails';
    final target = p.join(dir, '${syncHashFor(songId)}.mp3');
    Directory(target).createSync(recursive: true);

    await expectLater(
      writeAtomicSyncedFile(
        dir: dir,
        songId: songId,
        source: File(_mp3Fixture),
      ),
      throwsA(isA<FileSystemException>()),
    );

    final allNames = Directory(dir)
        .listSync()
        .map((e) => p.basename(e.path))
        .toList();
    expect(
      allNames.where((n) => n.endsWith('.part') || n.endsWith('.tmp')),
      isEmpty,
    );
    expect(_fileNames(Directory(dir)), [nomediaFileName]);
  });

  test('concurrent writes for two songs do not interfere', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    final mp3Source = File(_mp3Fixture);
    final flacSource = File(_flacFixture);

    final results = await Future.wait([
      writeAtomicSyncedFile(
        dir: dir,
        songId: 'srv1:concurrent-a',
        source: mp3Source,
      ),
      writeAtomicSyncedFile(
        dir: dir,
        songId: 'srv1:concurrent-b',
        source: flacSource,
      ),
    ]);

    expect(results[0], isNot(results[1]));
    expect(p.extension(results[0]), '.mp3');
    expect(p.extension(results[1]), '.flac');
    expect(File(results[0]).readAsBytesSync(), mp3Source.readAsBytesSync());
    expect(File(results[1]).readAsBytesSync(), flacSource.readAsBytesSync());
    expect(
      _fileNames(Directory(dir)),
      unorderedEquals([
        nomediaFileName,
        p.basename(results[0]),
        p.basename(results[1]),
      ]),
    );
  });

  test('lookup returns null for missing songs', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    expect(scanSyncedHashFiles(dir), isEmpty);
    expect(scanSyncedHashFiles(dir)[syncHashFor('missing')], isNull);

    await ensureHiddenSyncDir(dir);
    expect(scanSyncedHashFiles(dir)[syncHashFor('missing')], isNull);

    final outPath = await writeAtomicSyncedFile(
      dir: dir,
      songId: 'srv1:present',
      source: File(_mp3Fixture),
    );
    final found = scanSyncedHashFiles(dir);
    expect(found[syncHashFor('srv1:present')], outPath);
    expect(found[syncHashFor('missing')], isNull);
  });

  test('ids with slashes, colons and unicode map to flat files', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    final ids = [
      'srv1:album:track/1',
      'üñïçødé 🎵:клав',
      '../../escape/attempt',
      r'a\b:c',
    ];

    for (final id in ids) {
      final outPath = await writeAtomicSyncedFile(
        dir: dir,
        songId: id,
        source: File(_mp3Fixture),
      );
      expect(p.dirname(outPath), dir);
      expect(p.basename(outPath), '${syncHashFor(id)}.mp3');
      expect(p.isWithin(dir, outPath), isTrue);
      expect(File(outPath).existsSync(), isTrue);
    }

    expect(Directory(dir).listSync().whereType<Directory>(), isEmpty);
    expect(
      _fileNames(Directory(dir)),
      unorderedEquals([
        nomediaFileName,
        for (final id in ids) '${syncHashFor(id)}.mp3',
      ]),
    );
  });

  test('store never writes outside its directory', () async {
    final root = p.join(temp.path, 'nested', 'deep');
    final dir = p.join(root, hiddenSyncDirName);
    final ids = ['../../escaped', '/absolute/path', r'..\windows'];

    for (final id in ids) {
      final outPath = await writeAtomicSyncedFile(
        dir: dir,
        songId: id,
        source: File(_mp3Fixture),
      );
      expect(p.isWithin(dir, outPath), isTrue);
      expect(p.dirname(outPath), dir);
    }

    expect(Directory(root).listSync().map((e) => p.basename(e.path)), [
      hiddenSyncDirName,
    ]);
    expect(
      Directory(p.dirname(root)).listSync().map((e) => p.basename(e.path)),
      ['deep'],
    );
    expect(Directory(temp.path).listSync().map((e) => p.basename(e.path)), [
      'nested',
    ]);
    final writtenFiles = Directory(temp.path)
        .listSync(recursive: true)
        .whereType<File>()
        .toList();
    expect(writtenFiles, isNotEmpty);
    for (final file in writtenFiles) {
      expect(p.isWithin(dir, file.path), isTrue);
    }
  });

  test(
    'unrelated files in the store directory survive every operation',
    () async {
      final dir = p.join(temp.path, hiddenSyncDirName);
      await ensureHiddenSyncDir(dir);
      final notes = File(p.join(dir, 'unrelated.bin'))
        ..writeAsBytesSync(const [9, 8, 7]);
      final keepMp3 = File(p.join(dir, 'keep-me.mp3'))
        ..writeAsBytesSync(const [1, 2, 3]);

      void expectUnrelatedIntact() {
        expect(notes.existsSync(), isTrue);
        expect(notes.readAsBytesSync(), const [9, 8, 7]);
        expect(keepMp3.existsSync(), isTrue);
        expect(keepMp3.readAsBytesSync(), const [1, 2, 3]);
        expect(File(p.join(dir, nomediaFileName)).existsSync(), isTrue);
      }

      ensureHiddenSyncDirSync(dir);
      await ensureHiddenSyncDir(dir);
      expectUnrelatedIntact();

      final songId = 'srv1:unrelated';
      final mp3Path = await writeAtomicSyncedFile(
        dir: dir,
        songId: songId,
        source: File(_mp3Fixture),
      );
      expectUnrelatedIntact();

      await writeAtomicSyncedFile(
        dir: dir,
        songId: songId,
        source: File(_flacFixture),
      );
      expectUnrelatedIntact();
      expect(File(mp3Path).existsSync(), isFalse);

      scanSyncedHashFiles(dir);
      expectUnrelatedIntact();

      await expectLater(
        writeAtomicSyncedFile(
          dir: dir,
          songId: 'srv1:missing-source',
          source: File(p.join(temp.path, 'does-not-exist.mp3')),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expectUnrelatedIntact();
    },
  );
}
