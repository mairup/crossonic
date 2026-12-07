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
import 'package:crossonic/data/repositories/subsonic/models/song.dart';

/// The payload format version of a home snapshot. A row carrying any other
/// version does not decode and is treated as no snapshot at all, so a future
/// format change can never paint the wrong models.
const int homeSnapshotVersion = 1;

/// A decoded snapshot payload: the draw seed the items were rendered with
/// (null for sections that do not draw with the home seed) and the items
/// themselves, in their stored order.
typedef DecodedHomeSnapshot<T> = ({String? seed, List<T> items});

/// Serialises one home section's items into the `home_snapshot` payload
/// column: a versioned envelope around the JSON of the models.
String encodeHomeSnapshot({
  String? seed,
  required List<Map<String, dynamic>> items,
}) => jsonEncode({
  'v': homeSnapshotVersion,
  'seed': seed,
  'items': items,
});

/// Decodes a stored payload with [itemFromJson], or returns null when the
/// payload is undecodable: broken JSON, a foreign format version, or an item
/// that does not parse. A section paints no snapshot in that case and simply
/// waits for its load, exactly as before snapshots existed.
DecodedHomeSnapshot<T>? decodeHomeSnapshot<T>(
  String payload,
  T Function(Map<String, dynamic> json) itemFromJson,
) {
  try {
    final decoded = jsonDecode(payload);
    if (decoded is! Map<String, dynamic>) return null;
    if (decoded['v'] != homeSnapshotVersion) return null;
    final seed = decoded['seed'];
    if (seed != null && seed is! String) return null;
    final rawItems = decoded['items'];
    if (rawItems is! List) return null;
    final items = <T>[];
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) return null;
      items.add(itemFromJson(raw));
    }
    return (seed: seed as String?, items: items);
  } catch (_) {
    return null;
  }
}

/// The song section codec: [Song] already carries the generated
/// `toJson`/`fromJson` of its `json_annotation` mapping.
String encodeSongSnapshot(String? seed, List<Song> songs) => encodeHomeSnapshot(
  seed: seed,
  items: songs.map((song) => song.toJson()).toList(),
);

DecodedHomeSnapshot<Song>? decodeSongSnapshot(String payload) =>
    decodeHomeSnapshot<Song>(payload, Song.fromJson);

/// The release section codec.
String encodeAlbumSnapshot(String? seed, List<Album> albums) =>
    encodeHomeSnapshot(
      seed: seed,
      items: albums.map((album) => album.toJson()).toList(),
    );

DecodedHomeSnapshot<Album>? decodeAlbumSnapshot(String payload) =>
    decodeHomeSnapshot<Album>(payload, Album.fromJson);

/// The artist section codec.
String encodeArtistSnapshot(String? seed, List<Artist> artists) =>
    encodeHomeSnapshot(
      seed: seed,
      items: artists.map((artist) => artist.toJson()).toList(),
    );

DecodedHomeSnapshot<Artist>? decodeArtistSnapshot(String payload) =>
    decodeHomeSnapshot<Artist>(payload, Artist.fromJson);