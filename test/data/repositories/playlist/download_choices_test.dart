/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

Song makeSong({
  String id = 'song',
  String? contentType,
  String? suffix,
  int? size,
  Duration? duration,
  int? bitRate,
}) => Song(
  id: id,
  coverId: '',
  title: 'Title',
  displayArtist: 'Artist',
  artists: const [],
  album: null,
  genres: const [],
  duration: duration,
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
  size: size,
  suffix: suffix,
);

void main() {
  group('downloadChoices for a FLAC source', () {
    test('offers FLAC and MP3 320', () {
      final choices = downloadChoices(
        makeSong(
          contentType: 'audio/flac',
          size: 3565158,
          duration: const Duration(minutes: 3),
        ),
      );
      expect(choices.length, 2);

      final flac = choices.first;
      expect(flac.format, DownloadFormat.flac);
      expect(flac.mode, DownloadMode.plain);
      expect(flac.params, isEmpty);
      expect(flac.extension, '.flac');
      expect(flac.sizeBytes, 3565158);
      expect(flac.sizeIsEstimate, isFalse);
      expect(flac.label, 'FLAC');

      final mp3 = choices.last;
      expect(mp3.format, DownloadFormat.mp3);
      expect(mp3.mode, DownloadMode.stream);
      expect(mp3.params, {'format': 'mp3', 'maxBitRate': '320'});
      expect(mp3.extension, '.mp3');
      // 320 kbps is 40 kB/s
      expect(mp3.sizeBytes, 3 * 60 * 40960);
      expect(mp3.sizeIsEstimate, isTrue);
      expect(mp3.label, 'MP3 320');
    });

    test('an x-flac content type is a FLAC source', () {
      expect(downloadChoices(makeSong(contentType: 'audio/x-flac')).length, 2);
    });

    test('a content type with parameters is a FLAC source', () {
      expect(
        downloadChoices(makeSong(contentType: 'audio/flac; codecs=flac'))
            .length,
        2,
      );
    });

    test('a flac suffix with no content type is a FLAC source', () {
      expect(downloadChoices(makeSong(suffix: 'flac')).length, 2);
    });
  });

  group('downloadChoices for an mp3 source', () {
    test('offers the untouched original in one choice', () {
      final choices = downloadChoices(
        makeSong(contentType: 'audio/mpeg', size: 3565158, bitRate: 192),
      );
      expect(choices.length, 1);
      final choice = choices.single;
      expect(choice.format, DownloadFormat.original);
      expect(choice.mode, DownloadMode.plain);
      expect(choice.params, isEmpty);
      expect(choice.extension, '.mp3');
      expect(choice.sizeBytes, 3565158);
      expect(choice.sizeIsEstimate, isFalse);
      expect(choice.label, 'MP3');
    });

    test('an mp3 suffix with no content type is an mp3 source', () {
      final choice = downloadChoices(makeSong(suffix: 'mp3')).single;
      expect(choice.format, DownloadFormat.original);
      expect(choice.mode, DownloadMode.plain);
      expect(choice.extension, '.mp3');
    });
  });

  group('downloadChoices for a source that is neither flac nor mp3', () {
    for (final (contentType, suffix) in [
      ('audio/opus', 'opus'),
      ('audio/ogg', null),
      ('audio/mp4', 'm4a'),
      ('audio/x-wav', 'wav'),
      (null, null),
    ]) {
      test('$contentType is saved as a single mp3 transcode', () {
        final choices = downloadChoices(
          makeSong(contentType: contentType, suffix: suffix, bitRate: 179),
        );
        expect(choices.length, 1);
        final choice = choices.single;
        expect(choice.format, DownloadFormat.mp3);
        expect(choice.mode, DownloadMode.stream);
        expect(choice.params, {'format': 'mp3', 'maxBitRate': '320'});
        expect(choice.extension, '.mp3');
        expect(choice.sizeIsEstimate, isTrue);
        expect(choice.label, 'MP3');
      });
    }

    test('the size estimate follows the source bit rate', () {
      final lossy = downloadChoices(
        makeSong(
          contentType: 'audio/ogg',
          suffix: 'opus',
          bitRate: 179,
          duration: const Duration(minutes: 3),
        ),
      ).single;
      // 179 kbps is below the 320 kbps ceiling and is never up-sampled
      expect(lossy.sizeBytes, 3 * 60 * 179 * 128);
    });

    test('a source above the ceiling is estimated at 320 kbps', () {
      final loud = downloadChoices(
        makeSong(
          contentType: 'audio/mp4',
          bitRate: 1505,
          duration: const Duration(minutes: 3),
        ),
      ).single;
      expect(loud.sizeBytes, 3 * 60 * 40960);
    });

    test('with no bit rate the estimate stays at the 40 kB/s fallback', () {
      final choice = downloadChoices(
        makeSong(
          contentType: 'audio/opus',
          duration: const Duration(minutes: 3),
        ),
      ).single;
      expect(choice.sizeBytes, 3 * 60 * 40960);
    });
  });

  group('downloadSizeHint', () {
    test('is null when the size is unknown', () {
      final choices = downloadChoices(makeSong(contentType: 'audio/mpeg'));
      expect(choices.single.sizeBytes, isNull);
      expect(downloadSizeHint(choices.single), isNull);
    });

    test('shows a known exact size in MB', () {
      final choices = downloadChoices(
        makeSong(contentType: 'audio/mpeg', size: 3565158),
      );
      expect(choices.single.sizeIsEstimate, isFalse);
      expect(downloadSizeHint(choices.single), '3.4 MB');
    });

    test('marks a transcode estimate with the approximation sign', () {
      final choices = downloadChoices(
        makeSong(
          contentType: 'audio/flac',
          duration: const Duration(minutes: 3),
        ),
      );
      expect(downloadSizeHint(choices.last), '≈7.0 MB');
    });
  });

  group('defaultDownloadChoice', () {
    test('a FLAC source defaults to the mp3 transcode', () {
      final choice = defaultDownloadChoice(makeSong(contentType: 'audio/flac'));
      expect(choice.format, DownloadFormat.mp3);
      expect(choice.mode, DownloadMode.stream);
      expect(choice.label, 'MP3 320');
    });

    test('an mp3 source defaults to its single original choice', () {
      final choice = defaultDownloadChoice(makeSong(contentType: 'audio/mpeg'));
      expect(choice.format, DownloadFormat.original);
      expect(choice.mode, DownloadMode.plain);
    });

    test('a lossy source defaults to its single mp3 transcode', () {
      final choice = defaultDownloadChoice(makeSong(contentType: 'audio/opus'));
      expect(choice.format, DownloadFormat.mp3);
      expect(choice.mode, DownloadMode.stream);
      expect(choice.label, 'MP3');
    });
  });
}
