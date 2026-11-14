/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

Song makeSong(String contentType, int bitRate) => Song(
  id: 'song',
  coverId: '',
  title: 'Title',
  displayArtist: 'Artist',
  artists: const [],
  album: null,
  genres: const [],
  duration: null,
  bpm: null,
  trackNr: null,
  discNr: null,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: contentType,
  sampleRate: null,
  bitDepth: null,
  bitRate: bitRate,
);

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

  group('the file extension follows the download mode', () {
    test('a flac source downloads as an mp3 and is named .mp3', () {
      final song = makeSong('audio/flac', 900);
      final r = determineDownloadMode(song.contentType, song.bitRate);
      expect(r.mode, DownloadMode.stream);
      expect(r.params, {'format': 'mp3', 'maxBitRate': '320'});
      expect(downloadFilename(song, r.mode), endsWith('.mp3'));
    });

    test('mp3 at 320 is taken as the original file and named .mp3', () {
      final song = makeSong('audio/mpeg', 320);
      final r = determineDownloadMode(song.contentType, song.bitRate);
      expect(r.mode, DownloadMode.plain);
      expect(r.params, isEmpty);
      expect(downloadFilename(song, r.mode), endsWith('.mp3'));
    });

    test('opus is taken as the original file and named .opus', () {
      final song = makeSong('audio/opus', 128);
      final r = determineDownloadMode(song.contentType, song.bitRate);
      expect(r.mode, DownloadMode.plain);
      expect(downloadFilename(song, r.mode), endsWith('.opus'));
    });
  });
}
