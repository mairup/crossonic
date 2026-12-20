/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/local_library/folder_source_platform.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_tree_source.dart';
import 'package:crossonic/data/repositories/local_library/scan_worker.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart'
    show KeyValueStore;
import 'package:path/path.dart' as p;

/// The device's own music folder as the app sees it: the folder the scanner
/// indexes, the paths the player plays, and the label the local source shows.
///
/// Decoupled from in-app sync: personal local music is read-only and has its
/// own persisted folder setting ([localFolderKey]).
class LocalLibrarySource extends ChangeNotifier implements LocalSongSource {
  static const localFolderKey = 'local.library.dir';

  final db.Database database;
  final KeyValueStore? _keyValue;
  final SyncFolderSafClient _saf;
  late final Future<String?> Function({String? initialFolder}) _pickDirectory;

  /// The read-only Android SAF client used to list and read the local folder.
  SyncFolderSafClient get saf => _saf;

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
    notifyListeners();
  }

  /// Set while a scan runs so the scan status can report it.
  bool scanning = false;
  DateTime? scanStart;

  LocalLibrarySource({
    required this.database,
    this._folder,
    this.coverStore,
    this._keyValue,
    SyncFolderSafClient? saf,
    Future<String?> Function({String? initialFolder})? pickDirectory,
  }) : _saf = saf ?? MethodChannelSyncFolderSaf() {
    _pickDirectory = pickDirectory ?? defaultFolderPicker(saf: _saf);
  }

  /// Whether the user has configured a personal local music folder.
  bool get hasFolder => _folder != null && _folder!.isNotEmpty;

  /// Human-readable display label for the configured personal music folder.
  String get folderDisplay =>
      hasFolder ? formatSyncFolderDisplay(_folder!) : 'Not set';

  /// Loads the persisted local folder setting (adopting a legacy custom sync
  /// folder read-only on first run if present) and refreshes the path cache.
  Future<void> init() async {
    if (kIsWeb) return;
    final store = _keyValue;
    if (store != null) {
      var stored = await store.loadString(localFolderKey);
      if (stored == null || stored.isEmpty) {
        final legacy = await store.loadString(
          SongDownloader.legacySyncFolderKey,
        );
        if (legacy != null && legacy.isNotEmpty) {
          stored = legacy;
          await store.store(localFolderKey, legacy);
        }
      }
      if (stored != null && stored.isNotEmpty) {
        _folder = stored;
      }
    }
    if (hasFolder) {
      await refresh();
    }
    notifyListeners();
  }

  /// Opens the platform folder picker, saves the chosen folder, and scans it.
  /// Returns `true` if a folder was picked, `false` if canceled.
  Future<Result<bool>> pickFolder() async {
    if (kIsWeb) return const Result.ok(false);
    final String? chosen;
    try {
      chosen = await _pickDirectory(
        initialFolder: _folder != null && isSafTreeUri(_folder!)
            ? _folder
            : null,
      );
    } on Exception catch (e) {
      return Result.error(e);
    }
    if (chosen == null || chosen.isEmpty) return const Result.ok(false);
    final result = await setFolder(chosen);
    return switch (result) {
      Ok() => const Result.ok(true),
      Err(:final error) => Result.error(error),
    };
  }

  /// Sets the personal local music folder (read-only), persists it, and scans
  /// its contents. Never modifies or deletes any files on disk.
  Future<Result<void>> setFolder(String? requested) async {
    if (kIsWeb) return const Result.ok(null);
    final trimmed = requested?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      await clearFolder();
      return const Result.ok(null);
    }
    try {
      await _keyValue?.store(localFolderKey, trimmed);
    } on Exception catch (e) {
      return Result.error(e);
    }
    folder = trimmed;
    try {
      await scan();
    } on Exception catch (e) {
      return Result.error(e);
    }
    return const Result.ok(null);
  }

  /// Clears the configured local music folder setting and forgets the local
  /// index rows without touching any files on disk.
  Future<void> clearFolder() async {
    if (kIsWeb) return;
    await _keyValue?.remove(localFolderKey);
    _folder = null;
    await clear();
  }

  /// The name of the local source: the folder name for a plain path, a generic
  /// label for a SAF grant, whose real name is not readable on every platform.
  String get libraryLabel {
    final folder = this.folder;
    if (folder == null || folder.isEmpty) return "Local library";
    if (isSafTreeUri(folder) || isBookmarkUri(folder)) return "Local library";
    return p.basename(folder);
  }

  /// The fingerprint the last scan indexed, null before the first scan.
  String? _fingerprint;

  /// In-flight scan shared by concurrent [scan] / [scanIfChanged] callers.
  Future<ScanReport>? _activeScan;
  String? _activeScanFolder;

  /// Walks the configured folder and indexes it. An unconfigured folder yields
  /// an empty report. Concurrent calls for the same folder coalesce onto the
  /// in-flight scan; switching folders mid-scan queues a fresh scan for the new
  /// folder once the in-flight one finishes.
  Future<ScanReport> scan() {
    final targetFolder = folder;
    final active = _activeScan;
    if (active != null && _activeScanFolder == targetFolder) return active;
    final future = () async {
      if (active != null) {
        try {
          await active;
        } catch (_) {}
      }
      final listing = await _list();
      if (listing == null) return const ScanReport();
      return _scanWith(listing);
    }();
    return _track(future, targetFolder);
  }

  /// Rescans the folder only when it changed since the last scan.
  ///
  /// The app uses this when it comes back to the foreground: a full rescan is
  /// a stat walk of the folder, and foregrounding happens far more often than
  /// the folder changes. The fingerprint is taken from the same listing the
  /// scan would walk, so a changed folder costs one walk, and a resume with no
  /// change costs no database work at all. Returns whether a scan ran.
  Future<bool> scanIfChanged() async {
    final active = _activeScan;
    if (active != null) {
      await active;
      return false;
    }
    final listedFolder = folder;
    final listing = await _list();
    if (listing == null || listing.fingerprint == _fingerprint) return false;
    // a scan started or the folder changed while this one was listing
    if (_activeScan != null || folder != listedFolder) return false;
    await _track(_scanWith(listing), listedFolder);
    return true;
  }

  Future<ScanReport> _track(Future<ScanReport> scan, String? scanFolder) {
    late final Future<ScanReport> tracked;
    tracked = scan.whenComplete(() {
      if (identical(_activeScan, tracked)) {
        _activeScan = null;
        _activeScanFolder = null;
      }
    });
    _activeScan = tracked;
    _activeScanFolder = scanFolder;
    return tracked;
  }

  /// Lists the configured folder and fingerprints the listing; null when no
  /// folder is configured.
  Future<_Listing?> _list() async {
    final listedFolder = folder;
    final source = treeSourceFor(listedFolder, saf: _saf);
    if (source == null) return null;
    final startedAt = DateTime.now();
    final listing = await source.listAll();
    final fingerprint = await LocalLibraryScanner.fingerprintOfIsolate(
      listing.audio,
      folderImages: listing.folderImages,
    );
    return (
      folder: listedFolder,
      source: source,
      audio: listing.audio,
      folderImages: listing.folderImages,
      fingerprint: fingerprint,
      startedAt: startedAt,
    );
  }

  Future<ScanReport> _scanWith(_Listing listing) async {
    scanning = true;
    scanStart = DateTime.now();
    notifyListeners();
    final worker = kIsWeb ? null : ScanWorker();
    try {
      final report =
          await LocalLibraryScanner(
            database: database,
            source: listing.source,
            coverStore: coverStore,
            worker: worker,
          ).scan(
            entries: listing.audio,
            folderImages: listing.folderImages,
            listingStartedAt: listing.startedAt,
          );
      // only a scan that returned indexed this listing, and only if the user
      // has not switched folders while it was running
      if (folder == listing.folder) {
        _fingerprint = listing.fingerprint;
      }
      return report;
    } finally {
      await worker?.dispose();
      scanning = false;
      await refresh();
      notifyListeners();
    }
  }

  /// Clears the indexed rows, in-memory path cache, and fingerprint when the
  /// user explicitly clears the configured local folder.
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
    notifyListeners();
  }

  /// The playable location of an index row: its SAF document URI when the
  /// folder is a grant, else the absolute path under the configured folder.
  String? _resolve(String path, String? contentUri) {
    if (contentUri != null && contentUri.isNotEmpty) return contentUri;
    final folder = this.folder;
    if (folder == null || folder.isEmpty) return null;
    return p.join(folder, p.joinAll(path.split('/')));
  }

  /// The local file of a song: the SAF document URI when the folder is a grant,
  /// the absolute path when it is a plain folder. Null when the index has no
  /// such song.
  Future<String?> localPathFor(String scopedSongId) async {
    final row = await (database.select(
      database.localSongsTable,
    )..where((t) => t.uuid.equals(scopeRawId(scopedSongId)))).getSingleOrNull();
    if (row == null) return null;
    return _resolve(row.path, row.contentUri);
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
    return _resolve(row.path, row.contentUri);
  }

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

typedef _Listing = ({
  String? folder,
  LocalTreeSource source,
  List<LocalTreeEntry> audio,
  List<LocalTreeEntry> folderImages,
  String fingerprint,
  DateTime startedAt,
});
