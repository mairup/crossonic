/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// Cached per-album rollup of the local index, so every `getAlbumList2`
/// sort is an indexed read instead of a re-group plus a Dart sort.
///
/// The read paths (card t_44959eab) serve the whole `AlbumID3Model` from
/// these rows: the model fields the Dart regrouping used to compute per
/// call — oldest scannedAt (`created`), the summed per-track rounded
/// duration, the top genre, the star date and the artist sort key — are
/// columns here. `LocalAggregateWriter` keeps them in step with the index.
/// The seeded `random` sort stays Dart-side by nature — its order is a
/// hash of a caller seed, which no index can serve.
@TableIndex(
  name: 'local_album_aggregate_recent',
  columns: {#newestAddedAt},
)
@TableIndex(name: 'local_album_aggregate_name', columns: {#normalisedName})
@TableIndex(
  name: 'local_album_aggregate_artist',
  columns: {#albumArtistName, #normalisedName},
)
@TableIndex(
  name: 'local_album_aggregate_artist_id',
  columns: {#albumArtistId, #normalisedName},
)
@TableIndex(name: 'local_album_aggregate_year', columns: {#year})
@TableIndex(name: 'local_album_aggregate_play_count', columns: {#playCount})
class LocalAlbumAggregateTable extends Table {
  /// The local album id (`localAlbumId(album, albumArtist)`, `a-<sha256>`
  /// scheme).
  late final albumId = text()();

  /// The local artist id of the album artist, null when the album has no
  /// album-artist tag.
  late final albumArtistId = text().nullable()();

  late final name = text()();

  /// Lowercased, trimmed [name] — the alphabetical sort key.
  late final normalisedName = text()();

  late final albumArtistName = text()();

  /// Lowercased, trimmed [albumArtistName] — the alphabetical-by-artist
  /// sort key (same rule as [normalisedName]).
  late final normalisedAlbumArtist = text().nullable()();

  /// Null when no song of the album carries a year tag.
  late final year = integer().nullable()();

  late final songCount = integer().clientDefault(() => 0)();
  late final durationMs = integer().clientDefault(() => 0)();

  /// The album's duration the way `AlbumID3Model.duration` reports it: the
  /// sum of the songs' durations each rounded to whole seconds
  /// (`(durationMs + 500) ~/ 1000`, a null duration counting as 0). Not
  /// the rounded sum of [durationMs] — per-track rounding is the model's.
  late final durationSeconds = integer().nullable()();

  /// Cover of the album, if one is indexed for it.
  late final coverId = text().nullable()();

  /// Newest `scanned_at` among the album's indexed songs — the
  /// recently-added sort key.
  late final newestAddedAt = dateTime()();

  /// Oldest `scanned_at` among the album's indexed songs — the
  /// `AlbumID3Model.created` value the read paths report.
  late final oldestAddedAt = dateTime().nullable()();

  /// The most common raw genre among the album's songs, null when no song
  /// carries one — the `AlbumID3Model.genre` value and the `byGenre`
  /// filter key.
  late final topGenre = text().nullable()();

  /// Sum of the album's songs' play counts when play counts are available
  /// for the local source, else 0.
  late final playCount = integer().clientDefault(() => 0)();

  late final starred = boolean().clientDefault(() => false)();

  /// The favorites row's date when the album is starred, null otherwise —
  /// the `AlbumID3Model.starred` value and the starred-sort key. [starred]
  /// is the boolean projection of this column; the writer keeps both in
  /// step.
  late final starredAt = dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {albumId};

  @override
  String? get tableName => 'local_album_aggregate';
}