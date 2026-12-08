/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';

/// Reads and writes `folder_provenance`, the folder-to-server binding a sync
/// records when it writes into a folder. The binding answers "was this folder
/// imported from (or synced to) this server?", which lets a later sync match
/// the files already in the folder against the server's songs instead of
/// downloading everything from scratch.
///
/// Plain records, no [Result]: a provenance miss is never an error, it only
/// means the sync falls back to downloading.
class FolderProvenanceRepository {
  final db.Database _database;

  FolderProvenanceRepository({required this._database});

  /// The folder key every surface agrees on: forward slashes, no trailing
  /// slash, so a Windows path and its POSIX form name one row.
  static String normalizeFolder(String folder) {
    var normalized = folder.replaceAll(r'\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  /// Records (or refreshes) the binding of [folder] to [serverConfigId].
  /// Called from the sync write and from the scan backfill; re-recording on
  /// every sync keeps a moved folder's binding current under its new key.
  Future<void> record(String folder, String serverConfigId) async {
    final key = normalizeFolder(folder);
    await _database
        .into(_database.folderProvenanceTable)
        .insertOnConflictUpdate(
          db.FolderProvenanceTableCompanion.insert(
            folder: key,
            serverConfigId: serverConfigId,
            updatedAt: DateTime.now(),
          ),
        );
  }

  /// The server [folder] is bound to, or null when it was never synced from a
  /// server (or the binding was forgotten).
  Future<String?> serverForFolder(String folder) async {
    final row =
        await (_database.select(
              _database.folderProvenanceTable,
            )..where((t) => t.folder.equals(normalizeFolder(folder))))
            .getSingleOrNull();
    return row?.serverConfigId;
  }

  /// Drops the binding of [folder]. The files stay; the next sync simply
  /// downloads what it cannot match again.
  Future<void> forget(String folder) async {
    await (_database.delete(
      _database.folderProvenanceTable,
    )..where((t) => t.folder.equals(normalizeFolder(folder)))).go();
  }

  /// Counts [by] songs the sync matched from the folder instead of
  /// downloading. A statistic for the "Linked to" surface only.
  Future<void> bumpMatched(String folder, int by) async {
    if (by <= 0) return;
    final key = normalizeFolder(folder);
    final row =
        await (_database.select(
              _database.folderProvenanceTable,
            )..where((t) => t.folder.equals(key)))
            .getSingleOrNull();
    if (row == null) return;
    await (_database.update(
      _database.folderProvenanceTable,
    )..where((t) => t.folder.equals(key))).write(
      db.FolderProvenanceTableCompanion(
        matchedSongs: Value(row.matchedSongs + by),
      ),
    );
  }
}