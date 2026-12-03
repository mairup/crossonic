/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// One album folder whose `cover.jpg` this app wrote itself.
///
/// The row is the ownership record: a directory with a row has a cover the app
/// may replace (the art changed), a directory without one may hold the user's
/// own cover.jpg, which is never touched. [coverHash] is the sha256 hex of the
/// source bytes last written, so an unchanged cover is skipped without IO.
class SyncAlbumCoversTable extends Table {
  /// The album directory relative to the sync folder root, forward slashes.
  late final directory = text()();

  /// sha256 hex of the cover bytes this app last wrote.
  late final coverHash = text()();

  late final updatedAt = dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {directory};

  @override
  String? get tableName => 'sync_album_covers';
}
