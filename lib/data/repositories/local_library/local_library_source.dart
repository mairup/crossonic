/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/scan_worker.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// The device's own music folder as the app sees it: the folder the scanner
/// indexes, the paths the player plays, and the label the local source shows.
///
/// The folder is the existing sync-folder setting (a persistable SAF grant or a
/// plain path), so there is no second "local library" setting.
class LocalLibrarySource implements LocalSongSource {
  final db.Database database;

  /// The cover sink a scan writes the extracted art into. Attached after
  /// construction by the provider wiring, because the cover repository (the
  /// app's only cover store) is created after this source.
  LocalCoverStore? coverStore;

  String? _folder;

  /// The configured folder, null while the user has not picked one.
  String? get folder => _folder;

  set folder(String? value) {
    if (_folder == value) return;
    _folder = value;
    _fingerprint = null;
  }

  /// Set while a scan runs so the scan status can report it.
  bool scanning = false;
  DateTime? scanStart;

  /// Test seam: when set, [scan] and [scanIfChanged] resolve the configured
  /// folder to this source instead of the platform implementation, so a test
  /// can hold a listing open and model a change arriving mid-scan. Null in
  /// production, where [treeSourceFor] picks the platform source.
  @visibleForTesting
  LocalTreeSource? debugTreeSource;

  LocalTreeSource? _resolveTreeSource() =>
      debugTreeSource ?? treeSourceFor(folder);

  LocalLibrarySource({required this.database, String? folder, this.coverStore})
    : _folder = folder;

  /// The name of the local source: the folder name for a plain path, a generic
  /// label for a SAF grant, whose real name is not readable on every platform.
  String get libraryLabel {
    final folder = this.folder;
    if (folder == null || folder.isEmpty) return "Local library";
    if (folder.startsWith("content://") ||
        folder.startsWith("urlbookmark://")) {
      return "Local library";
    }
    return p.basename(folder);
  }

  /// The fingerprint the last scan indexed, null before the first scan.
  String? _fingerprint;

  /// In-flight scan shared by concurrent [scan] / [scanIfChanged] callers.
  Future<ScanReport>? _activeScan;

  Future<List<LocalTreeEntry>> _safeListFolderImages(
    LocalTreeSource source,
  ) async {
    try {
      return await source.listFolderImages();
    } catch (e, st) {
      Log.debug(
        "local library source: could not list folder images",
        e: e,
        st: st,
      );
      return const [];
    }
  }

  /// Walks the configured folder and indexes it. An unconfigured folder yields
  /// an empty report. Concurrent calls coalesce onto the in-flight scan.
  Future<ScanReport> scan() {
    final active = _activeScan;
    if (active != null) return active;
    final future = _runScan();
    _activeScan = future;
    return future;
  }

  Future<ScanReport> _runScan() async {
    try {
      final source = _resolveTreeSource();
      if (source == null) return const ScanReport();
      final listingStartedAt = DateTime.now();
      final entries = await source.list();
      final folderImages = await _safeListFolderImages(source);
      final fingerprint = await LocalLibraryScanner.fingerprintOfIsolate(
        entries,
        folderImages: folderImages,
      );
      return await _scanWith(
        source,
        entries,
        folderImages,
        fingerprint,
        listingStartedAt: listingStartedAt,
      );
    } finally {
      _activeScan = null;
    }
  }

  /// Rescans the folder only when it changed since the last scan.
  ///
  /// The app uses this when it comes back to the foreground: a full rescan is
  /// a stat walk of the folder, and foregrounding happens far more often than
  /// the folder changes. The fingerprint is taken from the same listing the
  /// scan would walk, so a changed folder costs one walk, and a resume with no
  /// change costs no database work at all. Returns whether a scan ran.
  ///
  /// A scan already in flight does not swallow the check: its listing may
  /// predate a change that arrived while it ran, so after it settles the
  /// fingerprint is evaluated again and the folder rescanned when it changed.
  Future<bool> scanIfChanged() async {
    // every wait re-evaluates instead of assuming the waited-for scan
    // captured the change: its fingerprint is taken from its own listing,
    // which may predate a file added while it ran
    while (true) {
      final active = _activeScan;
      if (active != null) {
        await active;
        continue;
      }
      final source = _resolveTreeSource();
      if (source == null) return false;
      final listingStartedAt = DateTime.now();
      final entries = await source.list();
      final folderImages = await _safeListFolderImages(source);
      final fingerprint = await LocalLibraryScanner.fingerprintOfIsolate(
        entries,
        folderImages: folderImages,
      );
      if (fingerprint == _fingerprint) {
        return false;
      }
      final raced = _activeScan;
      if (raced != null) {
        await raced;
        continue;
      }
      final future = _runScanWith(
        source,
        entries,
        folderImages,
        fingerprint,
        listingStartedAt: listingStartedAt,
      );
      _activeScan = future;
      await future;
      return true;
    }
  }

  Future<ScanReport> _runScanWith(
    LocalTreeSource source,
    List<LocalTreeEntry> entries,
    List<LocalTreeEntry> folderImages,
    String fingerprint, {
    required DateTime listingStartedAt,
  }) async {
    try {
      return await _scanWith(
        source,
        entries,
        folderImages,
        fingerprint,
        listingStartedAt: listingStartedAt,
      );
    } finally {
      _activeScan = null;
    }
  }

  Future<ScanReport> _scanWith(
    LocalTreeSource source,
    List<LocalTreeEntry> entries,
    List<LocalTreeEntry> folderImages,
    String fingerprint, {
    required DateTime listingStartedAt,
  }) async {
    scanning = true;
    scanStart = DateTime.now();
    // The tag reads (and the embedded-art decode behind them) run on a
    // worker isolate for the duration of this pass; web has no isolates and
    // the tests keep the scanner worker-less, so both read inline as before.
    final worker = kIsWeb ? null : ScanWorker();
    try {
      final report =
          await LocalLibraryScanner(
            database: database,
            source: source,
            coverStore: coverStore,
            worker: worker,
          ).scan(
            entries: entries,
            folderImages: folderImages,
            listingStartedAt: listingStartedAt,
          );
      // only a scan that returned indexed this listing: a throw above leaves
      // the old fingerprint so the next resume asks again
      _fingerprint = fingerprint;
      return report;
    } finally {
      await worker?.dispose();
      scanning = false;
      await refresh();
    }
  }

  /// Clears the indexed rows, in-memory path cache, and fingerprint when the
  /// user explicitly clears the configured sync folder.
  Future<void> clear() async {
    final active = _activeScan;
    if (active != null) {
      try {
        await active;
      } catch (_) {}
    }
    _fingerprint = null;
    _rows.clear();
    await database.delete(database.localSongsTable).go();
  }

  String _joinPath(String folder, String relativePath) =>
      p.join(folder, p.joinAll(relativePath.split('/')));

  /// The local file of a song: the SAF document URI when the folder is a grant,
  /// the absolute path when it is a plain folder. Null when the index has no
  /// such song.
  Future<String?> localPathFor(String scopedSongId) async {
    final row = await (database.select(
      database.localSongsTable,
    )..where((t) => t.uuid.equals(scopeRawId(scopedSongId)))).getSingleOrNull();
    if (row == null) return null;
    final contentUri = row.contentUri;
    if (contentUri != null && contentUri.isNotEmpty) return contentUri;
    final folder = this.folder;
    if (folder == null || folder.isEmpty) return null;
    return _joinPath(folder, row.path);
  }

  /// Whether the index has a playable file for the scoped local [id].
  @override
  bool isDownloaded(String id) => getPath(id) != null;

  /// The on-disk path of the scoped local [id], null when the index has no row.
  ///
  /// [LocalSongSource.getPath] is synchronous, so the index is cached: [refresh]
  /// loads it (on start and after every scan) and the row is re-read through
  /// [localPathFor] semantics. A content URI row is returned as-is.
  @override
  String? getPath(String id) {
    final row = _rows[scopeRawId(id)];
    if (row == null) return null;
    final contentUri = row.contentUri;
    if (contentUri != null && contentUri.isNotEmpty) return contentUri;
    final folder = this.folder;
    if (folder == null || folder.isEmpty) return null;
    return _joinPath(folder, row.path);
  }

  /// Whether the index holds any rows. The home cold-start gate reads it to
  /// tell a populated library (sections load immediately) from an empty one
  /// (the scan runs before the first section load), so a folder with
  /// pre-existing music is not shown as an empty home.
  bool get hasIndexedSongs => _rows.isNotEmpty;

  /// Loads the indexed rows the player consults into [_rows].
  Future<void> refresh() async {
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.state.equals('indexed'))).get();
    _rows
      ..clear()
      ..addEntries(
        rows.map(
          (row) =>
              MapEntry(row.uuid, (path: row.path, contentUri: row.contentUri)),
        ),
      );
  }

  final Map<String, ({String path, String? contentUri})> _rows = {};
}
