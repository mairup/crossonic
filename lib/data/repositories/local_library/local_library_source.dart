/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/local_library/local_aggregate_writer.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/scan_worker.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';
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
    _resetPersistedState();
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

  /// The fingerprint the last scan indexed, null before the first scan. Loaded
  /// from the persisted scan state on a cold start so an unchanged folder can
  /// be recognised without a walk; updated after every successful scan.
  String? _fingerprint;

  /// Whether the persisted scan state for the current folder has been read into
  /// memory. A cold start reads it once; a folder change resets it.
  bool _persistedStateLoaded = false;

  /// Root-directory signature of the last scan (plain folders): mtime in epoch
  /// millis and the number of direct children. The cheap unchanged check
  /// compares a fresh root stat against these, so a restart with an untouched
  /// root skips the walk. Null for a SAF grant, which has no cheap stat.
  int? _savedRootMtime;
  int? _savedRootCount;

  /// In-flight scan shared by concurrent [scan] / [scanIfChanged] callers.
  Future<ScanReport>? _activeScan;

  /// The folder's identity in the persisted scan state: its path (desktop /
  /// Android internal) or its SAF grant URI. Null while no folder is set.
  String? get _folderKey {
    final folder = _folder;
    if (folder == null || folder.isEmpty) return null;
    return folder;
  }

  /// Whether the configured folder is a provider-backed grant (SAF tree or an
  /// iOS bookmark) rather than a plain filesystem path.
  bool get _isProviderFolder {
    final folder = _folder;
    if (folder == null) return false;
    return folder.startsWith("content://") ||
        folder.startsWith("urlbookmark://");
  }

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
  ///
  /// This is the explicit full scan: it always walks, so a pull-to-refresh or
  /// the cold-start gate (which only runs it while the index is empty) sees
  /// every change. The fingerprint-gated resume check ([scanIfChanged]) is the
  /// path that skips the walk when nothing changed.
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
  /// The app uses this when it comes back to the foreground and on the cold
  /// start that finds a populated index: a full rescan is a stat walk of the
  /// folder, and that happens far more often than the folder changes. The
  /// fingerprint and the root signature of the last scan are persisted, so a
  /// restart with an unchanged folder costs no walk at all:
  ///
  ///  - a plain folder is checked by statting its root (mtime + entry count)
  ///    against the persisted signature; when they match, the walk is skipped;
  ///  - a SAF grant has no cheap stat, so it falls through to the walk, which
  ///    runs off the UI isolate and never blocks first paint.
  ///
  /// When the cheap check does not clear the folder, the listing is walked and
  /// fingerprinted exactly as before, so a changed folder still costs one walk
  /// and a resume with no change costs no database work. Returns whether a scan
  /// ran.
  ///
  /// A scan already in flight does not swallow the check: its listing may
  /// predate a change that arrived while it ran, so after it settles the
  /// fingerprint is evaluated again and the folder rescanned when it changed.
  Future<bool> scanIfChanged() async {
    // Set once an in-flight scan has been awaited. The re-evaluation then walks
    // instead of trusting the cheap root check: the scan just settled may have
    // indexed a listing that predates a change (its fingerprint comes from its
    // own listing), so the persisted root signature can be inconsistent with
    // that fingerprint, and a cheap "unchanged" would miss the change.
    var waitedForScan = false;
    // every wait re-evaluates instead of assuming the waited-for scan
    // captured the change: its fingerprint is taken from its own listing,
    // which may predate a file added while it ran
    while (true) {
      final active = _activeScan;
      if (active != null) {
        await active;
        waitedForScan = true;
        continue;
      }
      final source = _resolveTreeSource();
      if (source == null) return false;
      await _ensurePersistedStateLoaded();
      // Cheap unchanged check: a plain folder whose root signature still
      // matches the last scan is left alone — no walk, no database work. Only
      // trusted when a fingerprint was actually persisted, so a first run or a
      // foreign folder still scans, and skipped once a scan has been awaited
      // (see waitedForScan).
      if (!waitedForScan && _fingerprint != null) {
        final rootUnchanged = await _rootUnchanged();
        if (rootUnchanged == true) {
          return false;
        }
      }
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
        waitedForScan = true;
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
            folderKey: _folderKey,
          ).scan(
            entries: entries,
            folderImages: folderImages,
            listingStartedAt: listingStartedAt,
          );
      // only a scan that returned indexed this listing: a throw above leaves
      // the old fingerprint so the next resume asks again
      _fingerprint = fingerprint;
      await _persistScanState(
        fingerprint: fingerprint,
        entries: entries,
        folderImages: folderImages,
      );
      // the home snapshot invalidates on the index generation: bump it only
      // when this scan actually changed a row, so a skip-only pass leaves the
      // cached sections valid
      if (report.indexed + report.updated + report.removed > 0) {
        await _bumpIndexGeneration();
        // the aggregate rollups follow the same gate: a scan that changed a
        // row recomputes them from the new index, a skip-only pass writes
        // nothing. Best-effort like the generation bump — the rebuild is one
        // transaction, so a failure leaves the previous rollups intact and the
        // next changed scan or mutation recomputes them.
        try {
          await LocalAggregateWriter(database: database).rebuild();
        } catch (e, st) {
          Log.debug(
            'local library source: could not rebuild the aggregates',
            e: e,
            st: st,
          );
        }
      }
      return report;
    } finally {
      await worker?.dispose();
      scanning = false;
      await refresh();
    }
  }

  /// Clears the indexed rows, the persisted scan state, the in-memory path
  /// cache, and the fingerprint when the user explicitly clears the configured
  /// sync folder.
  Future<void> clear() async {
    final active = _activeScan;
    if (active != null) {
      try {
        await active;
      } catch (_) {}
    }
    _fingerprint = null;
    _resetPersistedState();
    _rows.clear();
    await database.delete(database.localSongsTable).go();
    // the rollups go with the songs: clearing the folder removes the affected
    // artist / album / genre aggregate rows, not just the indexed rows
    await LocalAggregateWriter(database: database).clear();
    final key = _folderKey;
    if (key != null) {
      try {
        await (database.delete(
          database.localScanStateTable,
        )..where((t) => t.folderKey.equals(key))).go();
        await (database.delete(
          database.localScanDirectoryTable,
        )..where((t) => t.folderKey.equals(key))).go();
      } catch (e, st) {
        Log.debug(
          "local library source: could not clear persisted scan state",
          e: e,
          st: st,
        );
      }
    }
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

  // ---------------------------------------------------------------------------
  // Persisted scan state (local_scan_state + local_scan_directory)
  // ---------------------------------------------------------------------------

  /// Reads the persisted scan state for the current folder into memory, once.
  ///
  /// A cold start needs the last fingerprint and the root signature before it
  /// can decide the folder is unchanged; reading them here keeps that decision
  /// off the walk. A folder that was never scanned (or whose state row is gone)
  /// leaves [_fingerprint] null, so the next scan runs.
  Future<void> _ensurePersistedStateLoaded() async {
    if (_persistedStateLoaded) return;
    _persistedStateLoaded = true;
    final key = _folderKey;
    if (key == null) return;
    try {
      final state = await (database.select(
        database.localScanStateTable,
      )..where((t) => t.folderKey.equals(key))).getSingleOrNull();
      if (state != null) {
        _fingerprint = state.fingerprint;
      }
      final root =
          await (database.select(
                database.localScanDirectoryTable,
              )..where((t) => t.folderKey.equals(key) & t.directory.equals("")))
              .getSingleOrNull();
      if (root != null) {
        _savedRootMtime = root.mtime.millisecondsSinceEpoch;
        _savedRootCount = root.size;
      }
    } catch (e, st) {
      Log.debug(
        "local library source: could not load persisted scan state",
        e: e,
        st: st,
      );
    }
  }

  /// Drops the in-memory persisted-state cache (folder changed or cleared).
  void _resetPersistedState() {
    _persistedStateLoaded = false;
    _savedRootMtime = null;
    _savedRootCount = null;
  }

  /// Stats the root of a plain folder: its mtime in epoch millis and the number
  /// of direct children. Null for a SAF grant (no cheap filesystem stat) or an
  /// unreadable root.
  Future<({int mtime, int count})?> _rootSignature() async {
    final folder = _folder;
    if (folder == null || folder.isEmpty || _isProviderFolder) return null;
    try {
      final directory = Directory(folder);
      if (!await directory.exists()) return null;
      final stat = await directory.stat();
      var count = 0;
      await for (final _ in directory.list(followLinks: false)) {
        count++;
      }
      return (mtime: stat.modified.millisecondsSinceEpoch, count: count);
    } catch (e, st) {
      Log.debug("local library source: root stat failed", e: e, st: st);
      return null;
    }
  }

  /// Whether the cheap root-signature check says the folder is unchanged: the
  /// root's mtime + entry count match what the last scan recorded. Returns null
  /// when the platform cannot answer cheaply (a SAF grant) or nothing was
  /// recorded, so the caller falls through to the walk.
  Future<bool?> _rootUnchanged() async {
    if (_savedRootMtime == null || _savedRootCount == null) return null;
    final signature = await _rootSignature();
    if (signature == null) return null;
    return signature.mtime == _savedRootMtime &&
        signature.count == _savedRootCount;
  }

  /// Persists the outcome of a successful scan: the fingerprint and the listing
  /// statistics in [db.LocalScanStateTable], and the root signature plus one row
  /// per visited directory in [db.LocalScanDirectoryTable] (the directory rows
  /// are the companion a future incremental scan diffs per subtree; the root row
  /// is what the cheap unchanged check reads).
  Future<void> _persistScanState({
    required String fingerprint,
    required List<LocalTreeEntry> entries,
    required List<LocalTreeEntry> folderImages,
  }) async {
    final key = _folderKey;
    if (key == null) return;
    final now = DateTime.now();
    final all = <LocalTreeEntry>[...entries, ...folderImages];
    var fileCount = 0;
    var totalBytes = 0;
    DateTime? newestMtime;
    for (final entry in all) {
      fileCount++;
      totalBytes += entry.size;
      final modified = entry.lastModified;
      if (newestMtime == null || modified.isAfter(newestMtime)) {
        newestMtime = modified;
      }
    }
    try {
      await database
          .into(database.localScanStateTable)
          .insertOnConflictUpdate(
            db.LocalScanStateTableCompanion(
              folderKey: Value(key),
              fingerprint: Value(fingerprint),
              fileCount: Value(fileCount),
              newestMtime: Value(newestMtime),
              totalBytes: Value(totalBytes),
              lastScanAt: Value(now),
            ),
          );

      // Per-directory rows: group the indexed entries by their parent directory
      // so a rescan can later diff one subtree without re-walking the rest. The
      // root itself is stored as an empty string with its own stat signature;
      // root-level files (parent ".") are covered by that root row, so only real
      // subdirectories get a row here.
      final directories = <String, ({DateTime mtime, int count})>{};
      for (final entry in all) {
        final parent = p.posix.dirname(entry.relativePath);
        if (parent == ".") continue;
        final existing = directories[parent];
        if (existing == null) {
          directories[parent] = (mtime: entry.lastModified, count: 1);
        } else {
          directories[parent] = (
            mtime: entry.lastModified.isAfter(existing.mtime)
                ? entry.lastModified
                : existing.mtime,
            count: existing.count + 1,
          );
        }
      }

      final signature = await _rootSignature();
      await database.transaction(() async {
        await (database.delete(
          database.localScanDirectoryTable,
        )..where((t) => t.folderKey.equals(key))).go();
        final companions = <db.LocalScanDirectoryTableCompanion>[];
        if (signature != null) {
          companions.add(
            db.LocalScanDirectoryTableCompanion(
              folderKey: Value(key),
              directory: const Value(""),
              mtime: Value(
                DateTime.fromMillisecondsSinceEpoch(signature.mtime),
              ),
              size: Value(signature.count),
            ),
          );
        }
        for (final entry in directories.entries) {
          companions.add(
            db.LocalScanDirectoryTableCompanion(
              folderKey: Value(key),
              directory: Value(entry.key),
              mtime: Value(entry.value.mtime),
              size: Value(entry.value.count),
            ),
          );
        }
        for (final companion in companions) {
          await database
              .into(database.localScanDirectoryTable)
              .insertOnConflictUpdate(companion);
        }
      });

      // keep the in-memory cache in step so a resume on the same instance does
      // not re-read the database
      _fingerprint = fingerprint;
      _savedRootMtime = signature?.mtime;
      _savedRootCount = signature?.count;
      _persistedStateLoaded = true;
    } catch (e, st) {
      Log.debug(
        "local library source: could not persist scan state",
        e: e,
        st: st,
      );
    }
  }

  /// Increments the monotonic `local_index_generation` counter so a home
  /// snapshot whose source signature reads it is invalidated. The row is seeded
  /// by the schema-20 migration; a missing row is created rather than skipped.
  Future<void> _bumpIndexGeneration() async {
    try {
      final row =
          await (database.select(database.keyValueTable)
                ..where((t) => t.key.equals("local_index_generation")))
              .getSingleOrNull();
      var current = 0;
      final raw = row?.value;
      if (raw != null) {
        current = int.tryParse(jsonDecode(raw).toString()) ?? 0;
      }
      await database
          .into(database.keyValueTable)
          .insertOnConflictUpdate(
            db.KeyValueTableCompanion(
              key: const Value("local_index_generation"),
              value: Value(jsonEncode(current + 1)),
            ),
          );
    } catch (e, st) {
      Log.debug(
        "local library source: could not bump the index generation",
        e: e,
        st: st,
      );
    }
  }
}
