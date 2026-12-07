/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// Directory listing of a scanned folder — the companion table to
/// [LocalScanStateTable]. One row per directory the walk visited, so the
/// fingerprint gate can diff per-directory mtime/size without re-walking,
/// and a future incremental scan can skip unchanged subtrees.
///
/// Storage only for now: the local scanner (follow-up card) writes these
/// rows; nothing reads them yet.
class LocalScanDirectoryTable extends Table {
  /// The folder the listing belongs to (a `local_scan_state` row).
  late final folderKey = text()();

  /// Directory relative to the folder root, forward slashes; the root
  /// itself is stored as an empty string.
  late final directory = text()();

  late final mtime = dateTime()();

  late final size = integer()();

  @override
  Set<Column<Object>> get primaryKey => {folderKey, directory};

  @override
  String? get tableName => 'local_scan_directory';
}