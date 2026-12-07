/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

// The home snapshot cache (card S3) persists the section's rendered models
// and restores them on the next cold start, so every field of every model
// the sections render must survive the JSON round-trip.

Song makeSong(String id) => Song(
  id: id,
  coverId: 'c-$id',
  title: 'Title $id',
  displayArtist: 'Artist',
  artists: [(id: 'ar-1', name: 'Artist')],
  album: (id: 'alb-1', name: 'Album'),
  genres: const ['Rock'],
  duration: const Duration(minutes: 3, seconds: 30),
  bpm: 120,
  trackNr: 4,
  discNr: 1,
  trackGain: -6.5,
  albumGain: -7.0,
  fallbackGain: -8.0,
  originalDate: Date(year: 1999),
  releaseDate: Date(year: 2000, month: 5, day: 1),
  contentType: 'audio/flac',
  sampleRate: 44100,
  bitDepth: 16,
  bitRate: 1411,
  size: 12345,
  suffix: 'flac',
);

Album makeFullAlbum() => Album(
  id: 'album-1',
  name: 'Album Name',
  coverId: 'cover-1',
  songs: [makeSong('s1'), makeSong('s2')],
  songCount: 2,
  displayArtist: 'Artist A',
  artists: [(id: 'a1', name: 'Artist A'), (id: 'a2', name: 'Artist B')],
  discTitles: {1: 'Disc One', 2: 'Disc Two'},
  releaseType: ReleaseType.remix,
  releaseDate: Date(year: 2001, month: 3, day: 4),
  originalDate: Date(year: 1999),
  version: 'Deluxe Edition',
  musicBrainzId: 'mbid-123',
);

Album makeMinimalAlbum() => Album(
  id: 'album-2',
  name: 'Minimal',
  coverId: 'cover-2',
  songs: null,
  songCount: 0,
  displayArtist: 'Unknown artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  releaseDate: null,
  originalDate: null,
  version: null,
  musicBrainzId: null,
);

void expectSameSong(Song a, Song b) {
  expect(b.id, a.id);
  expect(b.coverId, a.coverId);
  expect(b.title, a.title);
  expect(b.displayArtist, a.displayArtist);
  expect(b.artists.toList(), a.artists.toList());
  expect(b.album, a.album);
  expect(b.genres.toList(), a.genres.toList());
  expect(b.duration, a.duration);
  expect(b.bpm, a.bpm);
  expect(b.trackNr, a.trackNr);
  expect(b.discNr, a.discNr);
  expect(b.trackGain, a.trackGain);
  expect(b.albumGain, a.albumGain);
  expect(b.fallbackGain, a.fallbackGain);
  expect(b.originalDate, a.originalDate);
  expect(b.releaseDate, a.releaseDate);
  expect(b.contentType, a.contentType);
  expect(b.sampleRate, a.sampleRate);
  expect(b.bitDepth, a.bitDepth);
  expect(b.bitRate, a.bitRate);
  expect(b.size, a.size);
  expect(b.suffix, a.suffix);
}

void main() {
  Album roundTrip(Album album) =>
      Album.fromJson(jsonDecode(jsonEncode(album.toJson())));

  test('round-trips a fully populated album', () {
    final album = makeFullAlbum();

    final restored = roundTrip(album);

    expect(restored.id, album.id);
    expect(restored.name, album.name);
    expect(restored.coverId, album.coverId);
    expect(restored.songCount, album.songCount);
    expect(restored.displayArtist, album.displayArtist);
    expect(restored.artists.toList(), album.artists.toList());
    expect(restored.discTitles, album.discTitles);
    expect(restored.releaseType, album.releaseType);
    expect(restored.releaseDate, album.releaseDate);
    expect(restored.originalDate, album.originalDate);
    expect(restored.version, album.version);
    expect(restored.musicBrainzId, album.musicBrainzId);
    expect(restored.songs, isNotNull);
    expect(restored.songs!.length, 2);
    expectSameSong(restored.songs![0], album.songs![0]);
    expectSameSong(restored.songs![1], album.songs![1]);
  });

  test('round-trips a minimal album (null songs, empty disc titles)', () {
    final restored = roundTrip(makeMinimalAlbum());

    expect(restored.id, 'album-2');
    expect(restored.songs, isNull);
    expect(restored.discTitles, isEmpty);
    expect(restored.artists, isEmpty);
    expect(restored.releaseType, ReleaseType.album);
    expect(restored.releaseDate, isNull);
    expect(restored.originalDate, isNull);
    expect(restored.version, isNull);
    expect(restored.musicBrainzId, isNull);
  });

  test('round-trips every release type', () {
    for (final type in ReleaseType.values) {
      final album = makeFullAlbum();
      final restored = roundTrip(
        Album(
          id: album.id,
          name: album.name,
          coverId: album.coverId,
          songs: null,
          songCount: album.songCount,
          displayArtist: album.displayArtist,
          artists: album.artists,
          discTitles: album.discTitles,
          releaseType: type,
          releaseDate: album.releaseDate,
          originalDate: album.originalDate,
          version: album.version,
          musicBrainzId: album.musicBrainzId,
        ),
      );
      expect(restored.releaseType, type, reason: 'release type ${type.name}');
    }
  });

  test('an unknown release type falls back to album instead of throwing', () {
    // the codec path always normalises through jsonEncode/jsonDecode, so
    // the test does too: a raw toJson() map carries nested Date objects
    final json =
        jsonDecode(jsonEncode(makeFullAlbum().toJson()))
            as Map<String, dynamic>;
    json['releaseType'] = 'from-the-future';
    expect(Album.fromJson(json).releaseType, ReleaseType.album);
  });
}