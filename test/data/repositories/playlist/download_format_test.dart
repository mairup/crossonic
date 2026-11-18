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

    test('a lossy source is transcoded to mp3 on the fly', () {
      final r = determineDownloadMode('audio/opus', 128);
      expect(r.mode, DownloadMode.stream);
      expect(r.params, {'format': 'mp3', 'maxBitRate': '320'});
    });

    test('m4a, aac and wav sources are transcoded too', () {
      for (final type in ['audio/mp4', 'audio/aac', 'audio/x-wav']) {
        final r = determineDownloadMode(type, 1500);
        expect(r.mode, DownloadMode.stream, reason: type);
      }
    });

    test('an mp3 suffix with no content type stays the original file', () {
      final r = determineDownloadMode(null, 192, suffix: 'mp3');
      expect(r.mode, DownloadMode.plain);
      expect(r.params, isEmpty);
    });

    test('mp3 content type variants are the original file', () {
      for (final type in ['audio/mp3', 'audio/x-mpeg', 'audio/mpeg3']) {
        final r = determineDownloadMode(type, 192);
        expect(r.mode, DownloadMode.plain, reason: type);
      }
    });

    test('a source without metadata is transcoded, never a bare file', () {
      final r = determineDownloadMode(null, null);
      expect(r.mode, DownloadMode.stream);
      expect(r.params, {'format': 'mp3', 'maxBitRate': '320'});
    });

    test('a flac content type with parameters is transcoded', () {
      final r = determineDownloadMode('audio/flac; codecs=flac', null);
      expect(r.mode, DownloadMode.stream);
      expect(r.params, {'format': 'mp3', 'maxBitRate': '320'});
    });

    test('an x-flac content type is transcoded', () {
      final r = determineDownloadMode('audio/x-flac', null);
      expect(r.mode, DownloadMode.stream);
    });
  });

  group('normalizedContentType', () {
    test('drops parameters, surrounding whitespace and case', () {
      expect(normalizedContentType(' Audio/FLAC ; codecs=flac '), 'audio/flac');
      expect(normalizedContentType('audio/x-flac'), 'audio/x-flac');
      expect(normalizedContentType(null), isNull);
    });
  });

  group('download format key', () {
    test('a plain request is the original file', () {
      expect(
        downloadFormatKey(mode: DownloadMode.plain, params: const {}),
        'original',
      );
    });

    test('a transcode is named by its codec and ceiling', () {
      expect(
        downloadFormatKey(
          mode: DownloadMode.stream,
          params: const {'format': 'mp3', 'maxBitRate': '320'},
        ),
        'transcode:mp3:320',
      );
    });

    test('a stored download url is read as the original, ignoring auth', () {
      final uri = Uri.parse(
        'http://music.example:4533/rest/download?id=abc&u=mai&t=1&s=9f&token=xyz',
      );
      expect(downloadFormatKeyOfUri(uri), 'original');
    });

    test('a stored stream url is read as its transcode, ignoring auth', () {
      final uri = Uri.parse(
        'http://music.example:4533/rest/stream?id=abc&format=mp3'
        '&maxBitRate=320&u=mai&t=1&s=9f&token=xyz',
      );
      expect(downloadFormatKeyOfUri(uri), 'transcode:mp3:320');
    });

    test('the key agrees between a request and the url it builds', () {
      final params = {'format': 'mp3', 'maxBitRate': '320'};
      final built = Uri(
        path: '/rest/stream',
        queryParameters: {'id': 'abc', ...params, 'token': 'xyz'},
      );
      expect(
        downloadFormatKeyOfUri(built),
        downloadFormatKey(mode: DownloadMode.stream, params: params),
      );
    });
  });

  group('isFlacSource', () {
    test('recognizes flac content types and suffixes', () {
      expect(isFlacSource('audio/flac', null), isTrue);
      expect(isFlacSource('AUDIO/X-FLAC', null), isTrue);
      expect(isFlacSource('audio/flac; codecs=flac', null), isTrue);
      expect(isFlacSource(null, 'flac'), isTrue);
      expect(isFlacSource(null, 'FLAC'), isTrue);
    });

    test('does not treat other sources as flac', () {
      expect(isFlacSource('audio/mpeg', null), isFalse);
      expect(isFlacSource(null, 'mp3'), isFalse);
      expect(isFlacSource(null, null), isFalse);
    });
  });

  group('isMp3Source', () {
    test('recognizes mp3 content types and suffixes', () {
      expect(isMp3Source('audio/mpeg', null), isTrue);
      expect(isMp3Source('AUDIO/MPEG', null), isTrue);
      expect(isMp3Source('audio/mpeg; charset=binary', null), isTrue);
      expect(isMp3Source(null, 'mp3'), isTrue);
      expect(isMp3Source(null, 'MP3'), isTrue);
    });

    test('does not treat other sources as mp3', () {
      expect(isMp3Source('audio/flac', 'flac'), isFalse);
      expect(isMp3Source('audio/ogg', 'opus'), isFalse);
      expect(isMp3Source(null, null), isFalse);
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

    test('opus is transcoded and named .mp3', () {
      final song = makeSong('audio/opus', 128);
      final r = determineDownloadMode(song.contentType, song.bitRate);
      expect(r.mode, DownloadMode.stream);
      expect(downloadFilename(song, r.mode), endsWith('.mp3'));
    });
  });
}
