/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// Cached per-genre rollup of the local index for `getGenres` /
/// `getSongsByGenre`, so neither recomputes counts on every read.
///
/// Storage only for now: the local scanner / aggregate writer (follow-up
/// card) keeps these rows in sync; nothing reads them yet.
class LocalGenreAggregateTable extends Table {
  late final genre = text()();

  late final songCount = integer().clientDefault(() => 0)();
  late final albumCount = integer().clientDefault(() => 0)();

  @override
  Set<Column<Object>> get primaryKey => {genre};

  @override
  String? get tableName => 'local_genre_aggregate';
}