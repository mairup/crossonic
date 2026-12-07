/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart';

/// Per-folder scan state, so a resume/pull rescan can be gated on a
/// fingerprint: an unchanged folder costs one directory walk and zero
/// database work.
///
/// Storage only for now: the local scanner (follow-up card) writes these
/// rows; nothing reads them yet.
class LocalScanStateTable extends Table {
  /// The scanned folder's identity: its path (desktop) or SAF grant id
  /// (Android).
  late final folderKey = text()();

  /// Fingerprint of the folder at the last scan (file count + newest mtime
  /// + total size, as computed from the walk).
  late final fingerprint = text()();

  late final fileCount = integer().clientDefault(() => 0)();

  /// Newest file mtime seen in the folder; null for an empty folder.
  late final newestMtime = dateTime().nullable()();

  late final totalBytes = integer().clientDefault(() => 0)();

  /// Epoch of the last completed scan of this folder.
  late final lastScanAt = dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {folderKey};

  @override
  String? get tableName => 'local_scan_state';
}