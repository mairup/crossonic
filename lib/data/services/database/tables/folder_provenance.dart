/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// The server a sync folder was imported from or synced to. The binding lets a
/// later sync match the files already in the folder against the server's songs
/// instead of downloading everything from scratch: a folder that holds
/// server X's music is recorded once, and every sync pass of X consults it.
///
/// The folder key is the sync folder setting normalized to forward slashes
/// without a trailing slash, so a plain path and an SAF grant URI each map to
/// one row. A moved or renamed folder leaves a stale row behind; the row is
/// never permission to delete files, and the next sync re-records the binding
/// under the new key.
@TableIndex(name: 'folder_provenance_server', columns: {#serverConfigId})
class FolderProvenanceTable extends Table {
  /// The normalized folder key: absolute path or SAF tree URI, forward
  /// slashes, no trailing slash.
  late final folder = text()();

  /// The server registry id this folder is bound to.
  late final serverConfigId = text()();

  /// When the binding was last recorded or refreshed.
  late final updatedAt = dateTime()();

  /// How many songs the sync matched from the folder instead of downloading.
  /// A statistic for the "Linked to" surface, not a correctness input.
  late final matchedSongs = integer().clientDefault(() => 0)();

  @override
  Set<Column<Object>> get primaryKey => {folder};

  @override
  String? get tableName => 'folder_provenance';
}