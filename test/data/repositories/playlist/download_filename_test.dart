/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

Song makeSong({
  String id = 'song1',
  String title = 'Title',
  String displayArtist = 'Artist',
  String? contentType,
  String? suffix,
}) => Song(
  id: id,
  coverId: '',
  title: title,
  displayArtist: displayArtist,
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
  bitRate: null,
  suffix: suffix,
);

void main() {
  group('extensionFor', () {
    test('a transcoded download is always mp3', () {
      expect(extensionFor('audio/flac', DownloadMode.stream), '.mp3');
      expect(extensionFor(null, DownloadMode.stream), '.mp3');
    });

    test('a plain download takes the extension of the served content type', () {
      expect(extensionFor('audio/mpeg', DownloadMode.plain), '.mp3');
      expect(extensionFor('audio/opus', DownloadMode.plain), '.opus');
      expect(extensionFor('audio/ogg', DownloadMode.plain), '.ogg');
      expect(extensionFor('audio/aac', DownloadMode.plain), '.m4a');
      expect(extensionFor('audio/mp4', DownloadMode.plain), '.m4a');
      expect(extensionFor('audio/flac', DownloadMode.plain), '.flac');
    });

    test('content type matching ignores case and parameters', () {
      expect(extensionFor('AUDIO/MPEG', DownloadMode.plain), '.mp3');
      expect(
        extensionFor('audio/mpeg; charset=binary', DownloadMode.plain),
        '.mp3',
      );
    });

    test('an unknown content type gets a generic extension', () {
      expect(extensionFor(null, DownloadMode.plain), '.audio');
      expect(
        extensionFor('application/octet-stream', DownloadMode.plain),
        '.audio',
      );
    });

    test('mp3 aliases and x-flac keep their real extension', () {
      expect(extensionFor('audio/mp3', DownloadMode.plain), '.mp3');
      expect(extensionFor('audio/x-mpeg', DownloadMode.plain), '.mp3');
      expect(
        extensionFor('AUDIO/MP3; charset=binary', DownloadMode.plain),
        '.mp3',
      );
      expect(extensionFor('audio/x-flac', DownloadMode.plain), '.flac');
    });
  });

  group('downloadFilename', () {
    test('combines artist, title and extension', () {
      final song = makeSong(
        displayArtist: 'Miles Davis',
        title: 'So What',
        contentType: 'audio/mpeg',
      );
      expect(
        downloadFilename(song, DownloadMode.plain),
        'Miles Davis - So What.mp3',
      );
    });

    test('a flac source is named .mp3 because it is transcoded', () {
      final song = makeSong(contentType: 'audio/flac');
      expect(downloadFilename(song, DownloadMode.stream), 'Artist - Title.mp3');
    });

    test('path separators and reserved characters are dropped', () {
      final song = makeSong(
        displayArtist: 'AC/DC',
        title: 'Back:In "Black"?',
        contentType: 'audio/mpeg',
      );
      expect(
        downloadFilename(song, DownloadMode.plain),
        'ACDC - BackIn Black.mp3',
      );
    });

    test('backslashes, pipes and angle brackets are dropped', () {
      final song = makeSong(
        displayArtist: r'A\B',
        title: '<C>|D*E',
        contentType: 'audio/mpeg',
      );
      expect(downloadFilename(song, DownloadMode.plain), 'AB - CDE.mp3');
    });

    test('control characters are dropped', () {
      final song = makeSong(displayArtist: 'A', title: 'C\x00\u001fD');
      expect(downloadFilename(song, DownloadMode.plain), 'A - CD.audio');
    });

    test('whitespace runs collapse to one space and the name is trimmed', () {
      final song = makeSong(title: '  C   D  ');
      expect(downloadFilename(song, DownloadMode.plain), 'Artist - C D.audio');
    });

    test('the base name is capped at 120 characters and the extension is '
        'kept', () {
      final song = makeSong(
        displayArtist: 'A',
        title: 'x' * 300,
        contentType: 'audio/mpeg',
      );
      final name = downloadFilename(song, DownloadMode.plain);
      expect(name.length, 124);
      expect(name.endsWith('.mp3'), isTrue);
      expect(name.startsWith('A - xx'), isTrue);
    });

    test('a song identified only by its suffix keeps that extension', () {
      final song = makeSong(
        displayArtist: 'A',
        title: 'B',
        contentType: null,
        suffix: 'mp3',
      );
      expect(downloadFilename(song, DownloadMode.plain), 'A - B.mp3');
    });

    test('a song with no usable title is named by its id', () {
      expect(
        downloadFilename(
          makeSong(id: 'song123', title: '', displayArtist: 'A'),
          DownloadMode.plain,
        ),
        'song123.audio',
      );
      expect(
        downloadFilename(
          makeSong(id: 'song123', title: '   '),
          DownloadMode.plain,
        ),
        'song123.audio',
      );
      expect(
        downloadFilename(makeSong(id: 'ab/cd', title: ''), DownloadMode.plain),
        'abcd.audio',
      );
    });

    test('a song with no artist is named by its title', () {
      final song = makeSong(displayArtist: '', title: 'Solo');
      expect(downloadFilename(song, DownloadMode.plain), 'Solo.audio');
    });

    test('non-ascii tags are kept', () {
      final song = makeSong(
        displayArtist: 'Björk',
        title: 'Jóga – Live',
        contentType: 'audio/flac',
      );
      expect(
        downloadFilename(song, DownloadMode.stream),
        'Björk - Jóga – Live.mp3',
      );
    });
  });

  group('downloadFilenameForChoice', () {
    test('names the flac choice .flac and the mp3 choice .mp3', () {
      final song = makeSong(
        displayArtist: 'Artist',
        title: 'Title',
        contentType: 'audio/flac',
      );
      final choices = downloadChoices(song);
      expect(
        downloadFilenameForChoice(song, choices.first),
        'Artist - Title.flac',
      );
      expect(
        downloadFilenameForChoice(song, choices.last),
        'Artist - Title.mp3',
      );
    });

    test('names a transcoded lossy source .mp3', () {
      final song = makeSong(contentType: 'audio/opus');
      final choice = downloadChoices(song).single;
      expect(downloadFilenameForChoice(song, choice), 'Artist - Title.mp3');
    });

    test('names an mp3 source .mp3', () {
      final song = makeSong(contentType: 'audio/mpeg');
      final choice = downloadChoices(song).single;
      expect(downloadFilenameForChoice(song, choice), 'Artist - Title.mp3');
    });
  });

  group('safeFlatFilename', () {
    const forbidden = ['/', '\\', ':', '*', '?', '"', '<', '>', '|'];

    test('a scoped id loses the colon Android and Windows reject', () {
      final name = safeFlatFilename('0b8f2a4e:s09');
      expect(name.contains(':'), isFalse);
      for (final char in forbidden) {
        expect(name.contains(char), isFalse, reason: char);
      }
    });

    test('a plain legacy id is unchanged', () {
      expect(safeFlatFilename('song1'), 'song1');
    });

    test('the flat name round-trips back to the scoped id', () {
      for (final id in [
        'server-1:s09',
        'local:folder-abc',
        'song1',
        'a b%c',
        'CON',
        'x.',
      ]) {
        expect(songIdFromFlatFilename(safeFlatFilename(id)), id, reason: id);
      }
    });
  });
}
