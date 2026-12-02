/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

class CoverCacheTable extends Table {
  late final coverId = text()();
  late final size = integer()();
  late final fileFullyWritten = boolean()();
  late final downloadTime = dateTime()();
  late final validTill = dateTime()();
  late final fileSizeKB = integer()();

  /// The cover bytes, stored in the table only on web, where the table lives in
  /// IndexedDB and there is no cache directory to write to. Native keeps its
  /// bytes in cache files and leaves this null.
  late final bytes = blob().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {coverId, size};

  @override
  String? get tableName => "cover_cache";
}
