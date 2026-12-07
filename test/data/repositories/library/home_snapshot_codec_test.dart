/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/data/repositories/library/home_snapshot_codec.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

// The payload contract of the `home_snapshot` cache: a versioned envelope
// around the section's items, decodable or not at all — a payload that does
// not decode reads as "no snapshot", never as a wrong paint.

Song makeSong(String id) => Song(
  id: id,
  coverId: 'c-$id',
  title: 'Title $id',
  displayArtist: 'Artist',
  artists: [(id: 'ar-1', name: 'Artist')],
  album: (id: 'alb-1', name: 'Album'),
  genres: const ['Rock'],
  duration: const Duration(minutes: 3),
  bpm: 120,
  trackNr: 1,
  discNr: 1,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: Date(year: 2000),
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
);

Album makeAlbum(String id) => Album(
  id: id,
  name: 'Album $id',
  coverId: 'c-$id',
  songs: null,
  songCount: 3,
  displayArtist: 'Artist',
  artists: [(id: 'ar-1', name: 'Artist')],
  discTitles: const {},
  releaseType: ReleaseType.album,
  releaseDate: Date(year: 2001),
  originalDate: null,
  version: null,
  musicBrainzId: null,
);

Artist makeArtist(String id) => Artist(
  id: id,
  name: 'Artist $id',
  coverId: 'c-$id',
  albums: null,
  albumCount: 2,
  genres: const ['Rock'],
);

void main() {
  group('envelope', () {
    test('carries the format version, the seed and the items', () {
      final payload = encodeHomeSnapshot(
        seed: 'seed-1',
        items: [makeSong('s1').toJson()],
      );
      final decoded = jsonDecode(payload) as Map<String, dynamic>;

      expect(decoded['v'], homeSnapshotVersion);
      expect(decoded['seed'], 'seed-1');
      expect((decoded['items'] as List).length, 1);
    });

    test('a null seed round-trips', () {
      final decoded = decodeHomeSnapshot<Song>(
        encodeHomeSnapshot(seed: null, items: [makeSong('s1').toJson()]),
        Song.fromJson,
      );

      expect(decoded, isNotNull);
      expect(decoded!.seed, isNull);
      expect(decoded.items.single.id, 's1');
    });
  });

  group('song codec', () {
    test('round-trips items and seed', () {
      final songs = [makeSong('s1'), makeSong('s2')];

      final decoded = decodeSongSnapshot(
        encodeSongSnapshot('seed-9', songs),
      );

      expect(decoded, isNotNull);
      expect(decoded!.seed, 'seed-9');
      expect(decoded.items.length, 2);
      expect(decoded.items[0].id, 's1');
      expect(decoded.items[0].title, 'Title s1');
      expect(decoded.items[0].releaseDate, Date(year: 2000));
      expect(decoded.items[1].id, 's2');
    });

    test('round-trips an empty section', () {
      final decoded = decodeSongSnapshot(encodeSongSnapshot(null, []));

      expect(decoded, isNotNull);
      expect(decoded!.items, isEmpty);
    });
  });

  group('album codec', () {
    test('round-trips items and seed', () {
      final albums = [makeAlbum('a1'), makeAlbum('a2')];

      final decoded = decodeAlbumSnapshot(
        encodeAlbumSnapshot('seed-9', albums),
      );

      expect(decoded, isNotNull);
      expect(decoded!.seed, 'seed-9');
      expect(decoded.items.length, 2);
      expect(decoded.items[0].id, 'a1');
      expect(decoded.items[0].songCount, 3);
      expect(decoded.items[1].id, 'a2');
    });
  });

  group('artist codec', () {
    test('round-trips items and seed', () {
      final artists = [makeArtist('ar1'), makeArtist('ar2')];

      final decoded = decodeArtistSnapshot(
        encodeArtistSnapshot('seed-9', artists),
      );

      expect(decoded, isNotNull);
      expect(decoded!.seed, 'seed-9');
      expect(decoded.items.length, 2);
      expect(decoded.items[0].id, 'ar1');
      expect(decoded.items[0].albumCount, 2);
      expect(decoded.items[1].id, 'ar2');
    });
  });

  group('undecodable payloads read as no snapshot', () {
    test('broken JSON', () {
      expect(decodeSongSnapshot('{not json'), isNull);
      expect(decodeAlbumSnapshot(''), isNull);
    });

    test('a foreign format version', () {
      final payload = jsonEncode({
        'v': homeSnapshotVersion + 1,
        'seed': null,
        'items': [makeSong('s1').toJson()],
      });
      expect(decodeSongSnapshot(payload), isNull);
    });

    test('items that are not a list of maps', () {
      expect(
        decodeSongSnapshot(jsonEncode({'v': 1, 'seed': null, 'items': 5})),
        isNull,
      );
      expect(
        decodeSongSnapshot(
          jsonEncode({'v': 1, 'seed': null, 'items': ['s1']}),
        ),
        isNull,
      );
    });

    test('an item that does not parse as the model', () {
      // a song payload where the id is missing
      final item = makeSong('s1').toJson()..remove('id');
      expect(
        decodeSongSnapshot(
          jsonEncode({'v': 1, 'seed': null, 'items': [item]}),
        ),
        isNull,
      );
    });

    test('a non-string seed', () {
      final payload = jsonEncode({
        'v': 1,
        'seed': 42,
        'items': [makeSong('s1').toJson()],
      });
      expect(decodeSongSnapshot(payload), isNull);
    });
  });
}