/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('determineDownloadMode', () {
    test('flac is transcoded server-side to mp3 at 320 kbps', () {
      final r = determineDownloadMode('audio/flac', 900);
      expect(r.mode, DownloadMode.stream);
      expect(r.params, {'format': 'mp3', 'maxBitRate': '320'});
    });

    test('flac in uppercase mime is transcoded too', () {
      final r = determineDownloadMode('AUDIO/FLAC', null);
      expect(r.mode, DownloadMode.stream);
      expect(r.params['format'], 'mp3');
    });

    test('mp3 at lower bitrate is taken as the original file', () {
      final r = determineDownloadMode('audio/mpeg', 192);
      expect(r.mode, DownloadMode.plain);
      expect(r.params, isEmpty);
    });

    test('mp3 at 320 is taken as the original file, not re-encoded', () {
      final r = determineDownloadMode('audio/mpeg', 320);
      expect(r.mode, DownloadMode.plain);
      expect(r.params, isEmpty);
    });

    test('lossy formats like opus are taken as the original file', () {
      final r = determineDownloadMode('audio/opus', 128);
      expect(r.mode, DownloadMode.plain);
      expect(r.params, isEmpty);
    });

    test('a source without metadata is taken as the original file', () {
      final r = determineDownloadMode(null, null);
      expect(r.mode, DownloadMode.plain);
      expect(r.params, isEmpty);
    });
  });
}
