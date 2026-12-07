/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:flutter_test/flutter_test.dart';

// The home snapshot cache (card S3) persists the section's rendered models
// and restores them on the next cold start, so every field of the artist
// model must survive the JSON round-trip.

Artist makeFullArtist() => Artist(
  id: 'artist-1',
  name: 'Artist A',
  coverId: 'cover-1',
  albums: [
    Album(
      id: 'album-1',
      name: 'First Album',
      coverId: 'c1',
      songs: null,
      songCount: 10,
      displayArtist: 'Artist A',
      artists: [(id: 'artist-1', name: 'Artist A')],
      discTitles: const {},
      releaseType: ReleaseType.album,
      releaseDate: Date(year: 2001),
      originalDate: Date(year: 2001),
      version: null,
      musicBrainzId: null,
    ),
  ],
  albumCount: 5,
  genres: ['Rock', 'Pop'],
);

Artist makeMinimalArtist() => Artist(
  id: 'artist-2',
  name: 'Unknown Artist',
  coverId: 'cover-2',
  albums: null,
  albumCount: null,
  genres: null,
);

void main() {
  Artist roundTrip(Artist artist) =>
      Artist.fromJson(jsonDecode(jsonEncode(artist.toJson())));

  test('round-trips a fully populated artist', () {
    final artist = makeFullArtist();

    final restored = roundTrip(artist);

    expect(restored.id, artist.id);
    expect(restored.name, artist.name);
    expect(restored.coverId, artist.coverId);
    expect(restored.albumCount, artist.albumCount);
    expect(restored.genres, artist.genres);
    expect(restored.albums, isNotNull);
    expect(restored.albums!.length, 1);
    final album = restored.albums!.single;
    final original = artist.albums!.single;
    expect(album.id, original.id);
    expect(album.name, original.name);
    expect(album.coverId, original.coverId);
    expect(album.songCount, original.songCount);
    expect(album.displayArtist, original.displayArtist);
    expect(album.artists.toList(), original.artists.toList());
    expect(album.releaseType, original.releaseType);
    expect(album.releaseDate, original.releaseDate);
    expect(album.originalDate, original.originalDate);
  });

  test('round-trips a minimal artist (null albums, count and genres)', () {
    final restored = roundTrip(makeMinimalArtist());

    expect(restored.id, 'artist-2');
    expect(restored.albums, isNull);
    expect(restored.albumCount, isNull);
    expect(restored.genres, isNull);
  });
}