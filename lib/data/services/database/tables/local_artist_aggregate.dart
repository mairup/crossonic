/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// Cached per-artist rollup of the local index, so `getArtists` can be an
/// ORDER BY over an index instead of a full re-group in Dart on every read.
///
/// The read paths (card t_44959eab) serve `ArtistID3Model` from these rows;
/// `LocalAggregateWriter` keeps them in step with the index, including the
/// artist's star date.
@TableIndex(name: 'local_artist_aggregate_sort', columns: {#indexKey, #name})
class LocalArtistAggregateTable extends Table {
  /// The local artist id (`localArtistId(name)`, `r-<sha256>` scheme).
  late final artistId = text()();

  late final name = text()();

  /// Normalised initial letter for index browsing: the uppercased first
  /// character when it is A-Z, otherwise `#` (same rule as the local
  /// service's `_indexKey`).
  late final indexKey = text()();

  late final albumCount = integer().clientDefault(() => 0)();
  late final songCount = integer().clientDefault(() => 0)();
  late final durationMs = integer().clientDefault(() => 0)();

  /// Newest `scanned_at` among the artist's indexed songs.
  late final newestAddedAt = dateTime()();

  /// The favorites row's date when the artist is starred, null otherwise —
  /// the `ArtistID3Model.starred` value the read paths report.
  late final starredAt = dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {artistId};

  @override
  String? get tableName => 'local_artist_aggregate';
}