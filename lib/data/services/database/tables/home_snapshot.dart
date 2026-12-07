/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// Cached render payload for one home section, so a home load that changed
/// nothing can be served from the database instead of re-fanning out over
/// every source.
///
/// Storage only for now: the home snapshot writer (follow-up card) fills
/// these rows; nothing reads them yet.
class HomeSnapshotTable extends Table {
  /// Section identity plus its render parameters, e.g. `releases:20`.
  late final sectionKey = text()();

  /// The data version this snapshot was computed from: the local index
  /// generation (the `local_index_generation` key_value row) plus the
  /// per-server last-sync stamps. A mismatch with the current signature
  /// invalidates the snapshot — one comparison, no content diffing.
  late final sourceSignature = text()();

  /// Serialised models the section renders.
  late final payload = text()();

  /// Epoch milliseconds.
  late final computedAt = integer()();

  @override
  Set<Column<Object>> get primaryKey => {sectionKey};

  @override
  String? get tableName => 'home_snapshot';
}