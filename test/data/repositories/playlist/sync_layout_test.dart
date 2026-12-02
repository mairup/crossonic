/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/sync_layout.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

Song makeSong({
  String id = 'song1',
  String title = 'Title',
  String displayArtist = 'Artist',
  Iterable<({String id, String name})> artists = const [],
  ({String id, String name})? album,
  int? trackNr,
  int? discNr,
  Date? releaseDate,
  Date? originalDate,
  String? contentType,
  String? suffix,
}) => Song(
  id: id,
  coverId: '',
  title: title,
  displayArtist: displayArtist,
  artists: artists,
  album: album,
  genres: const [],
  duration: null,
  bpm: null,
  trackNr: trackNr,
  discNr: discNr,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: originalDate,
  releaseDate: releaseDate,
  contentType: contentType,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
  suffix: suffix,
);

void main() {
  group('syncRelativePath', () {
    test('builds artist, album with year, track and title', () {
      final song = makeSong(
        displayArtist: 'Test Artist',
        title: 'Opening Track',
        album: (id: 'a1', name: 'First Album'),
        releaseDate: Date(year: 2019),
        trackNr: 1,
        suffix: 'mp3',
      );
      expect(
        syncRelativePath(song),
        'Test Artist/First Album (2019)/01 - Opening Track.mp3',
      );
    });

    test('zero pads track one and keeps track twelve two digits', () {
      final album = (id: 'a1', name: 'Album');
      final first = makeSong(album: album, trackNr: 1, suffix: 'mp3');
      final twelfth = makeSong(album: album, trackNr: 12, suffix: 'mp3');
      expect(syncRelativePath(first), 'Artist/Album/01 - Title.mp3');
      expect(syncRelativePath(twelfth), 'Artist/Album/12 - Title.mp3');
    });

    test('a missing album name becomes Unknown Album', () {
      final song = makeSong(trackNr: 3, suffix: 'mp3');
      expect(syncRelativePath(song), 'Artist/Unknown Album/03 - Title.mp3');
    });

    test('a missing year omits the year suffix entirely', () {
      final song = makeSong(
        album: (id: 'a1', name: 'Album'),
        trackNr: 5,
        suffix: 'mp3',
      );
      expect(syncRelativePath(song), 'Artist/Album/05 - Title.mp3');
    });

    test('disc two gets a Disc 2 directory', () {
      final song = makeSong(
        album: (id: 'a1', name: 'Album'),
        releaseDate: Date(year: 2020),
        discNr: 2,
        trackNr: 1,
        suffix: 'mp3',
      );
      expect(
        syncRelativePath(song),
        'Artist/Album (2020)/Disc 2/01 - Title.mp3',
      );
    });

    test('disc one gets no disc directory', () {
      final song = makeSong(
        album: (id: 'a1', name: 'Album'),
        discNr: 1,
        trackNr: 1,
        suffix: 'mp3',
      );
      expect(syncRelativePath(song), 'Artist/Album/01 - Title.mp3');
    });

    test('sanitizes slashes, colons, control chars and whitespace runs', () {
      final song = makeSong(
        title: 'A/B:C\x00  D',
        album: (id: 'a1', name: 'Alb/um'),
        trackNr: 2,
        suffix: 'mp3',
      );
      expect(syncRelativePath(song), 'Artist/Album/02 - ABC D.mp3');
    });

    test('an empty title falls back to the sanitized id', () {
      final song = makeSong(
        id: 'ab/cd',
        title: '   ',
        album: (id: 'a1', name: 'Album'),
        trackNr: 4,
        suffix: 'mp3',
      );
      expect(syncRelativePath(song), 'Artist/Album/04 - abcd.mp3');
    });

    test('uses the first album artist over the display artist', () {
      final song = makeSong(
        displayArtist: 'Track Artist',
        artists: const [(id: 'ar1', name: 'Album Artist')],
        album: (id: 'a1', name: 'Album'),
        trackNr: 1,
        suffix: 'mp3',
      );
      expect(syncRelativePath(song), 'Album Artist/Album/01 - Title.mp3');
    });

    test('falls back to the display artist without album artists', () {
      final song = makeSong(
        displayArtist: 'Display Artist',
        album: (id: 'a1', name: 'Album'),
        trackNr: 1,
        suffix: 'mp3',
      );
      expect(syncRelativePath(song), 'Display Artist/Album/01 - Title.mp3');
    });

    test('uses original date when there is no release date', () {
      final song = makeSong(
        album: (id: 'a1', name: 'Album'),
        originalDate: Date(year: 1999),
        trackNr: 1,
        suffix: 'mp3',
      );
      expect(syncRelativePath(song), 'Artist/Album (1999)/01 - Title.mp3');
    });

    test('uses forward slashes and has no leading slash', () {
      final song = makeSong(
        album: (id: 'a1', name: 'Album'),
        releaseDate: Date(year: 2021),
        discNr: 2,
        trackNr: 7,
        suffix: 'mp3',
      );
      final path = syncRelativePath(song);
      expect(path.startsWith('/'), isFalse);
      expect(path.contains(r'\'), isFalse);
      expect(path.split('/').length, 4);
    });
  });

  group('syncDirectoryFor', () {
    test('returns only the directory part', () {
      final song = makeSong(
        displayArtist: 'Test Artist',
        album: (id: 'a1', name: 'First Album'),
        releaseDate: Date(year: 2019),
        discNr: 2,
        trackNr: 1,
        suffix: 'mp3',
      );
      expect(syncDirectoryFor(song), 'Test Artist/First Album (2019)/Disc 2');
    });
  });

  group('extension', () {
    test('a known suffix wins, lower cased', () {
      for (final suffix in ['mp3', 'flac', 'ogg', 'opus', 'm4a']) {
        final song = makeSong(
          album: (id: 'a1', name: 'Album'),
          trackNr: 1,
          contentType: 'audio/anything',
          suffix: suffix.toUpperCase(),
        );
        expect(syncRelativePath(song).endsWith('.$suffix'), isTrue);
      }
    });

    test('derives the extension from the content type', () {
      final expected = {
        'audio/opus': '.opus',
        'audio/ogg': '.ogg',
        'audio/aac': '.m4a',
        'audio/mp4': '.m4a',
        'audio/mpeg': '.mp3',
        'audio/flac': '.flac',
      };
      expected.forEach((contentType, extension) {
        final song = makeSong(
          album: (id: 'a1', name: 'Album'),
          trackNr: 1,
          contentType: contentType,
        );
        expect(
          syncRelativePath(song).endsWith(extension),
          isTrue,
          reason: contentType,
        );
      });
    });

    test('ignores content type case and parameters', () {
      final song = makeSong(
        album: (id: 'a1', name: 'Album'),
        trackNr: 1,
        contentType: 'AUDIO/MPEG; charset=binary',
      );
      expect(syncRelativePath(song), 'Artist/Album/01 - Title.mp3');
    });

    test('an unknown or missing content type defaults to mp3', () {
      for (final contentType in [null, 'application/octet-stream']) {
        final song = makeSong(
          album: (id: 'a1', name: 'Album'),
          trackNr: 1,
          contentType: contentType,
        );
        expect(syncRelativePath(song).endsWith('.mp3'), isTrue);
      }
    });
  });

  group('sanitizeSyncComponent', () {
    test('drops forbidden and control characters', () {
      expect(sanitizeSyncComponent('A/B\\C:D*E?F"G<H>I|J'), 'ABCDEFGHIJ');
      expect(sanitizeSyncComponent('A\x00B\x1fC\x7fD'), 'ABCD');
    });

    test('collapses whitespace runs and trims', () {
      expect(sanitizeSyncComponent('  A   B  '), 'A B');
    });
  });

  group('twoDigit', () {
    test('pads to two digits', () {
      expect(twoDigit(0), '00');
      expect(twoDigit(1), '01');
      expect(twoDigit(12), '12');
      expect(twoDigit(123), '123');
    });
  });
}
