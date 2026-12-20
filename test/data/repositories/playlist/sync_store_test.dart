/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:typed_data';

import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/playlist/sync_store.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

const _mp3Fixture =
    'test/fixtures/local_library/Test Artist/Second Album (2021)/01 - Alpha.mp3';
const _flacFixture =
    'test/fixtures/local_library/Test Artist/Second Album (2021)/03 - Gamma.flac';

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

void main() {
  late Directory temp;
  late Uint8List sampleJpeg;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('sync_store_test');
    final image = img.Image(width: 4, height: 4);
    img.fill(image, color: img.ColorRgb8(0x22, 0x88, 0xCC));
    sampleJpeg = Uint8List.fromList(img.encodeJpg(image, quality: 90));
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('ensureHiddenSyncDir creates dir and .nomedia marker', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    await ensureHiddenSyncDir(dir);

    expect(Directory(dir).existsSync(), isTrue);
    expect(File(p.join(dir, nomediaFileName)).existsSync(), isTrue);
  });

  test(
    'writeAtomicSyncedFile stores flat hash with embedded tags and cover, no subdirectories or cover.jpg',
    () async {
      final dir = p.join(temp.path, hiddenSyncDirName);
      final source = File(_mp3Fixture);
      final song = _song('srv1:song42');

      final outPath = await writeAtomicSyncedFile(
        dir: dir,
        songId: song.id,
        source: source,
        song: song,
        coverBytes: sampleJpeg,
      );

      expect(p.dirname(outPath), dir);
      expect(p.basename(outPath), '${syncHashFor(song.id)}.mp3');
      // No subdirectories and no separate cover.jpg
      final entries = Directory(dir).listSync();
      expect(entries.whereType<Directory>(), isEmpty);
      expect(
        entries.map((e) => p.basename(e.path)),
        unorderedEquals([nomediaFileName, '${syncHashFor(song.id)}.mp3']),
      );

      final tags = const AudioMetadataTagReader().read(File(outPath));
      expect(tags.title, 'Synced Track');
      expect(tags.artist, 'Synced Artist');
      expect(tags.album, 'Synced Album');
      expect(tags.cover, sampleJpeg);
    },
  );

  test(
    'writeAtomicSyncedFile replaces old extension when quality changes',
    () async {
      final dir = p.join(temp.path, hiddenSyncDirName);
      final song = _song('srv1:song42');

      final flacPath = await writeAtomicSyncedFile(
        dir: dir,
        songId: song.id,
        source: File(_flacFixture),
        song: song,
        coverBytes: sampleJpeg,
      );
      expect(p.extension(flacPath), '.flac');

      final mp3Path = await writeAtomicSyncedFile(
        dir: dir,
        songId: song.id,
        source: File(_mp3Fixture),
        song: song,
        coverBytes: sampleJpeg,
      );
      expect(p.extension(mp3Path), '.mp3');
      expect(File(flacPath).existsSync(), isFalse);
      expect(File(mp3Path).existsSync(), isTrue);
    },
  );

  test('scanSyncedHashFiles ignores .nomedia, .part, and .tmp files', () async {
    final dir = p.join(temp.path, hiddenSyncDirName);
    await ensureHiddenSyncDir(dir);
    final hash = syncHashFor('srv1:abc');
    File(p.join(dir, '$hash.mp3')).writeAsBytesSync([1, 2, 3]);
    File(p.join(dir, '${syncHashFor("srv1:inflight")}.part'))
        .writeAsBytesSync([1]);
    File(p.join(dir, '$hash.12345.tmp')).writeAsBytesSync([1]);

    final found = scanSyncedHashFiles(dir);
    expect(found.keys, [hash]);
    expect(found[hash], p.join(dir, '$hash.mp3'));
  });

  test('sweepOrphanSyncTmpFiles removes only .tmp files', () {
    final dir = p.join(temp.path, hiddenSyncDirName);
    ensureHiddenSyncDirSync(dir);
    final hash = syncHashFor('srv1:s9');
    final good = File(p.join(dir, '$hash.mp3'))..writeAsBytesSync([1, 2]);
    final part = File(p.join(dir, '$hash.part'))..writeAsBytesSync([3, 4]);
    final tmp1 = File(p.join(dir, '$hash.111.tmp'))..writeAsBytesSync([5]);
    final tmp2 = File(p.join(dir, 'other.222.tmp'))..writeAsBytesSync([6]);

    final removed = sweepOrphanSyncTmpFiles(dir);

    expect(removed, 2);
    expect(tmp1.existsSync(), isFalse);
    expect(tmp2.existsSync(), isFalse);
    expect(good.existsSync(), isTrue);
    expect(part.existsSync(), isTrue);
    expect(File(p.join(dir, nomediaFileName)).existsSync(), isTrue);
  });
}
