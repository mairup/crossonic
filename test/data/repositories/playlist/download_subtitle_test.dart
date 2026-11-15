/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_subtitle.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

Song makeSong({String displayArtist = 'Artist', String? album}) => Song(
  id: 'song1',
  coverId: '',
  title: 'Title',
  displayArtist: displayArtist,
  artists: const [],
  album: album == null ? null : (id: 'album1', name: album),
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
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
  suffix: null,
);

void main() {
  test('artist and album are joined by a middle dot', () {
    expect(downloadSubtitle(makeSong(album: 'Album')), 'Artist · Album');
  });

  test('a song without an album shows the artist alone', () {
    expect(downloadSubtitle(makeSong()), 'Artist');
  });

  test('an empty album name does not leave a separator behind', () {
    expect(downloadSubtitle(makeSong(album: '')), 'Artist');
    expect(downloadSubtitle(makeSong(album: '   ')), 'Artist');
  });

  test('an empty artist skips its part instead of the album', () {
    expect(
      downloadSubtitle(makeSong(displayArtist: '', album: 'Album')),
      'Album',
    );
  });

  test('a song with neither artist nor album has no subtitle', () {
    expect(downloadSubtitle(makeSong(displayArtist: '')), isNull);
    expect(downloadSubtitle(makeSong(displayArtist: ' ', album: '  ')), isNull);
  });

  test('both parts are trimmed', () {
    expect(
      downloadSubtitle(makeSong(displayArtist: ' Artist ', album: ' Album ')),
      'Artist · Album',
    );
  });
}
