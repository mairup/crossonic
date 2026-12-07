/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/local_library/scan_worker.dart';
import 'package:flutter_test/flutter_test.dart';

const fixturePath = 'test/fixtures/local_library';
const openingPath =
    '$fixturePath/Test Artist/First Album (2019)/01 - Opening Track.mp3';
const corruptPath =
    '$fixturePath/Test Artist/First Album (2019)/05 - Corrupt.mp3';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the worker reads tags and embedded art off the isolate', () async {
    final worker = ScanWorker();
    addTearDown(worker.dispose);

    final result = await worker.read(openingPath);

    expect(result, isNotNull, reason: 'the worker must answer a job');
    expect(result!.error, isNull);
    final tags = result.tags!;
    expect(tags.title, 'Opening Track');
    expect(tags.artist, 'Test Artist');
    expect(tags.album, 'First Album');
    expect(tags.trackNumber, 1);
    expect(tags.durationMs, greaterThan(0));
    // the embedded art rides back as plain bytes
    expect(tags.cover, isNotNull);
    expect(
      tags.cover!.take(4).toList(),
      [0x89, 0x50, 0x4E, 0x47],
      reason: 'embedded art is a PNG',
    );
  });

  test('wantCover false skips the art decode', () async {
    final worker = ScanWorker();
    addTearDown(worker.dispose);

    final result = await worker.read(openingPath, wantCover: false);

    expect(result!.error, isNull);
    expect(result.tags!.cover, isNull);
  });

  test('a corrupt file answers with an error, never with tags', () async {
    final worker = ScanWorker();
    addTearDown(worker.dispose);

    final result = await worker.read(corruptPath);

    expect(result, isNotNull);
    expect(result!.tags, isNull);
    expect(result.error, isNotNull);
  });

  test('sequential jobs keep their index pairing', () async {
    final worker = ScanWorker();
    addTearDown(worker.dispose);

    final first = await worker.read(openingPath);
    final second = await worker.read(corruptPath);

    expect(first!.error, isNull);
    expect(first.tags!.title, 'Opening Track');
    expect(second!.tags, isNull);
    expect(second.error, isNotNull);
  });

  test(
    'after dispose, read answers null so the caller falls back inline',
    () async {
      final worker = ScanWorker();
      await worker.read(openingPath);
      await worker.dispose();

      expect(await worker.read(openingPath), isNull);
      expect(worker.fellBack, isFalse, reason: 'dispose is not a fallback');
    },
  );
}