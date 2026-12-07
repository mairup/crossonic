/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/helpers.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/opensubsonic/models/albumid3_model.dart';

enum ReleaseType { live, remix, demo, compilation, single, ep, album }

class Album {
  final String id;
  final String name;
  final String coverId;
  final List<Song>? songs;
  final int songCount;
  final String displayArtist;
  final Iterable<({String id, String name})> artists;
  final Map<int, String> discTitles;
  final ReleaseType releaseType;
  final Date? releaseDate;
  final Date? originalDate;
  final String? version;
  final String? musicBrainzId;

  Album({
    required this.id,
    required this.name,
    required this.coverId,
    required this.releaseDate,
    required this.originalDate,
    required this.songs,
    required this.songCount,
    required this.displayArtist,
    required this.artists,
    required this.discTitles,
    required this.releaseType,
    required this.version,
    required this.musicBrainzId,
  });

  factory Album.fromJson(Map<String, dynamic> json) => Album(
    id: json['id'] as String,
    name: json['name'] as String,
    coverId: json['coverId'] as String,
    songs: (json['songs'] as List<dynamic>?)
        ?.map((s) => Song.fromJson(s as Map<String, dynamic>))
        .toList(),
    songCount: (json['songCount'] as num).toInt(),
    displayArtist: json['displayArtist'] as String,
    artists: (json['artists'] as List<dynamic>)
        .map(
          (a) => (
            id: (a as Map<String, dynamic>)['id'] as String,
            name: a['name'] as String,
          ),
        )
        .toList(),
    discTitles: (json['discTitles'] as Map<String, dynamic>?)
        ?.map((k, v) => MapEntry(int.parse(k), v as String)) ??
        {},
    releaseType: ReleaseType.values.firstWhere(
      (t) => t.name == json['releaseType'],
      orElse: () => ReleaseType.album,
    ),
    releaseDate: json['releaseDate'] == null
        ? null
        : Date.fromJson(json['releaseDate'] as Map<String, dynamic>),
    originalDate: json['originalDate'] == null
        ? null
        : Date.fromJson(json['originalDate'] as Map<String, dynamic>),
    version: json['version'] as String?,
    musicBrainzId: json['musicBrainzId'] as String?,
  );

  /// JSON mapping for the home snapshot cache: every field round-trips, so
  /// a painted section restores exactly what the load rendered. Hand-written
  /// (not `json_annotation`) because the model carries record fields, an
  /// int-keyed map and an enum, which the generator does not map cleanly.
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'coverId': coverId,
    'songs': songs?.map((s) => s.toJson()).toList(),
    'songCount': songCount,
    'displayArtist': displayArtist,
    'artists': artists
        .map((a) => <String, dynamic>{'id': a.id, 'name': a.name})
        .toList(),
    'discTitles': discTitles.map((k, v) => MapEntry(k.toString(), v)),
    'releaseType': releaseType.name,
    'releaseDate': releaseDate?.toJson(),
    'originalDate': originalDate?.toJson(),
    'version': version,
    'musicBrainzId': musicBrainzId,
  };

  factory Album.fromAlbumID3Model(
    AlbumID3Model album, {
    Iterable<Song>? songs,
    String? serverId,
  }) {
    String scoped(String id) => serverId == null ? id : scopeId(serverId, id);

    ReleaseType releaseType = ReleaseType.album;
    for (String type in album.releaseTypes ?? []) {
      type = type.toLowerCase().trim();
      final t = ReleaseType.values.firstWhere(
        (t) => t.name == type,
        orElse: () => ReleaseType.album,
      );
      if (t.index < releaseType.index) {
        releaseType = t;
      }
    }

    Date? originalDate;
    if (album.originalReleaseDate != null &&
        album.originalReleaseDate!.year != null) {
      originalDate = Date.fromItemDateModel(album.originalReleaseDate!);
    } else if (album.year != null) {
      originalDate = Date(year: album.year!, month: null, day: null);
    }

    Date? releaseDate;
    if (album.releaseDate != null && album.releaseDate!.year != null) {
      releaseDate = Date.fromItemDateModel(album.releaseDate!);
    } else if (album.year != null) {
      releaseDate = Date(year: album.year!, month: null, day: null);
    }

    if (releaseDate != null) {
      if (originalDate != null) {
        if (originalDate > releaseDate) {
          releaseDate = originalDate;
        }
      } else {
        originalDate = releaseDate;
      }
    }

    return Album(
      id: scoped(album.id),
      name: album.name,
      coverId: scoped(album.coverArt ?? album.id),
      displayArtist:
          emptyToNull(album.displayArtist) ??
          album.artists?.map((a) => a.name).join(", ") ??
          album.artist ??
          "Unknown artist",
      artists:
          album.artists?.map((a) => (id: scoped(a.id), name: a.name)) ??
          (album.artist != null && album.artistId != null
              ? [(id: scoped(album.artistId!), name: album.artist!)]
              : []),
      originalDate: originalDate,
      releaseDate: releaseDate,
      songs: songs?.toList(),
      songCount: album.songCount,
      discTitles: {
        for (var d in album.discTitles ?? <({int disc, String title})>[])
          d.disc: d.title,
      },
      releaseType: releaseType,
      version: emptyToNull(album.version),
      musicBrainzId: emptyToNull(album.musicBrainzId),
    );
  }
}
