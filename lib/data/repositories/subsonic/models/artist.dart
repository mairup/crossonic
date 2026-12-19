/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/opensubsonic/models/artistid3_model.dart';

class Artist {
  final String id;
  final String name;
  final String coverId;
  final List<Album>? albums;
  final int? albumCount;
  final List<String>? genres;

  Artist({
    required this.id,
    required this.name,
    required this.coverId,
    required this.albums,
    required this.albumCount,
    required this.genres,
  });

  factory Artist.fromArtistID3Model(ArtistID3Model a, {String? serverId}) {
    String scoped(String id) => serverId == null ? id : scopeId(serverId, id);

    final genreOccurrences = <String, int>{};
    a.album
        ?.expand(
          (a) =>
              a.genres?.map((g) => g.name).toList() ??
              (a.genre != null && a.genre!.isNotEmpty
                  ? [a.genre!]
                  : <String>[]),
        )
        .forEach((g) => genreOccurrences[g] = (genreOccurrences[g] ?? 0) + 1);
    final genres =
        (genreOccurrences.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value)))
            .map((entry) => entry.key)
            .toList();
    return Artist(
      id: scoped(a.id),
      name: a.name,
      albums: a.album
          ?.map((a) => Album.fromAlbumID3Model(a, serverId: serverId))
          .toList(),
      albumCount: a.albumCount,
      coverId: scoped(a.coverArt ?? a.id),
      genres: genres,
    );
  }
}
