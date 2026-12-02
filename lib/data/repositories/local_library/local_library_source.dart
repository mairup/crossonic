/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:path/path.dart' as p;

/// The device's own music folder as the app sees it: the folder the scanner
/// indexes, the paths the player plays, and the label the local source shows.
///
/// The folder is the existing sync-folder setting (a persistable SAF grant or a
/// plain path), so there is no second "local library" setting.
class LocalLibrarySource {
  final db.Database database;
  final LocalCoverStore? coverStore;

  /// The configured folder, null while the user has not picked one.
  String? folder;

  /// Set while a scan runs so the scan status can report it.
  bool scanning = false;
  DateTime? scanStart;

  LocalLibrarySource({required this.database, this.folder, this.coverStore});

  /// The name of the local source: the folder name for a plain path, a generic
  /// label for a SAF grant, whose real name is not readable on every platform.
  String get libraryLabel {
    final folder = this.folder;
    if (folder == null || folder.isEmpty) return "Local library";
    if (folder.startsWith("content://") || folder.startsWith("urlbookmark://")) {
      return "Local library";
    }
    return p.basename(folder);
  }

  /// Walks the configured folder and indexes it. An unconfigured folder yields
  /// an empty report.
  Future<ScanReport> scan() async {
    final source = treeSourceFor(folder);
    if (source == null) return const ScanReport();
    scanning = true;
    scanStart = DateTime.now();
    try {
      return await LocalLibraryScanner(
        database: database,
        source: source,
        coverStore: coverStore,
      ).scan();
    } finally {
      scanning = false;
    }
  }

  /// The local file of a song: the SAF document URI when the folder is a grant,
  /// the absolute path when it is a plain folder. Null when the index has no
  /// such song.
  Future<String?> localPathFor(String scopedSongId) async {
    final row = await (database.select(database.localSongsTable)
          ..where((t) => t.uuid.equals(scopeRawId(scopedSongId))))
        .getSingleOrNull();
    if (row == null) return null;
    final contentUri = row.contentUri;
    if (contentUri != null && contentUri.isNotEmpty) return contentUri;
    final folder = this.folder;
    if (folder == null || folder.isEmpty) return null;
    return p.join(folder, row.path);
  }
}
