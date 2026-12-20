/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/tag_bytes_writer.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_failure_cooldown.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/playlist/downloader_storage.dart';
import 'package:crossonic/data/repositories/playlist/sync_store.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/save_file.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart'
    show KeyValueStore;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

enum DownloadStatus { none, enqueued, downloading, downloaded }

/// Snapshot of the background sync, for the settings status display.
class SyncProgress {
  const SyncProgress({
    this.total = 0,
    this.downloaded = 0,
    this.queued = 0,
    this.downloading = 0,
    this.paused = 0,
    this.failed = 0,
    this.target,
  });

  final int total;
  final int downloaded;
  final int queued;
  final int downloading;
  final int paused;
  final int failed;

  /// The song in flight, for the display to name.
  final ({String title, String artist})? target;

  /// Songs that are in the offline library but not finalized on disk yet.
  int get remaining => total - downloaded;
}

/// The format songs in the offline library are stored in.
enum SyncQuality { best, compressed }

/// The collection kind a sync request names.
enum SyncCollectionType { album, artist }

class SongDownloader extends ChangeNotifier implements LocalSongSource {
  static const _taskGroup = "song_download";

  /// Key the "keep every favorite song offline" setting is stored under.
  static const favoritesDownloadKey = "favorites.download";

  /// Key the "keep every favorite album offline" setting is stored under.
  static const favoriteAlbumsDownloadKey = "favorites.albums.download";

  /// Key the offline-library storage quality is stored under.
  static const syncQualityKey = "sync.quality";

  /// Key controlling whether background sync may transfer over mobile data.
  static const syncOnMobileDataKey = "sync.mobile_data";

  /// Legacy key from older builds that stored a custom sync folder. Never
  /// written or deleted by the downloader — kept as a constant only so
  /// [LocalLibrarySource] can optionally adopt it read-only on upgrade.
  static const legacySyncFolderKey = "sync.download.dir";

  static const defaultSyncQuality = SyncQuality.compressed;

  static SyncQuality syncQualityFromStored(String? stored) =>
      SyncQuality.values.firstWhere(
        (quality) => quality.name == stored,
        orElse: () => defaultSyncQuality,
      );

  final db.Database _db;
  final AuthRepository _auth;
  final SubsonicService _subsonic;
  final SubsonicRepository _subsonicRepo;
  final KeyValueStore _keyValue;
  final FavoritesRepository _favorites;
  final http.Client _client;
  final bool _ownsClient;
  final SaveBytesToDisk _saveBytes;
  final SaveUrlToDisk _saveUrl;
  final Future<bool> Function(DownloadTask) _enqueue;
  final Future<({DownloadMode mode, Map<String, String> params})?> Function(
    String songId,
  )
  _localFormat;
  late final Future<String> Function() _defaultDir;
  late final void Function() _syncPass;
  late final Future<({BaseDirectory base, String directory})> Function()
  _taskLocation;

  final DownloadFailureCooldown _failures = DownloadFailureCooldown();
  final Map<String, DownloadStatus> _downloadStatus = {};

  /// Finalized synced files: songId -> absolute path inside `<appSupport>/.sync`.
  final Map<String, String> _syncedFiles = {};

  /// Song IDs currently running [finalizeDownload] so [_update] skips them.
  final Set<String> _finalizing = {};

  final Set<String> _paused = {};
  final Set<(SyncCollectionType, String)> _syncedCollections = {};

  /// Supplies cover bytes for embedding into synced and exported files.
  /// Attached after construction by provider wiring because CoverRepository
  /// depends on earlier repositories.
  CoverBytesLoader? coverBytes;

  String? _dir;
  SyncQuality _syncQuality = defaultSyncQuality;
  bool _downloadFavorites = false;
  bool _downloadFavoriteAlbums = false;
  bool _syncOnMobileData = false;
  bool _disposed = false;
  Timer? _updateDebounce;
  Future<void>? _runningUpdate;
  Future<void>? _initFuture;

  SongDownloader({
    required this._db,
    required this._auth,
    required this._subsonic,
    required this._subsonicRepo,
    required this._keyValue,
    required this._favorites,
    http.Client? client,
    SaveBytesToDisk? saveBytes,
    SaveUrlToDisk? saveUrl,
    Future<bool> Function(DownloadTask)? enqueue,
    Future<({DownloadMode mode, Map<String, String> params})?> Function(
      String songId,
    )?
    localFormat,
    Future<String> Function()? defaultDir,
    void Function()? syncPass,
    Future<({BaseDirectory base, String directory})> Function()? taskLocation,
    this.coverBytes,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _saveBytes = saveBytes ?? saveBytesToDisk,
       _saveUrl = saveUrl ?? saveUrlToDisk,
       _enqueue = enqueue ?? ((task) => FileDownloader().enqueue(task)),
       _localFormat = localFormat ?? ((id) => _localSongFormat(_db, id)) {
    _defaultDir =
        defaultDir ??
        () async {
          final support = await getApplicationSupportDirectory();
          return path.join(support.path, hiddenSyncDirName);
        };
    _syncPass = syncPass ?? (() => update(true));
    _taskLocation =
        taskLocation ??
        () async => (
          base: BaseDirectory.applicationSupport,
          directory: hiddenSyncDirName,
        );
    _favorites.addListener(_onFavoritesChanged);
  }

  /// Local sync exists only on native platforms.
  bool get localSyncSupported => !kIsWeb;

  SyncQuality get syncQuality => _syncQuality;

  bool get downloadFavorites => _downloadFavorites;

  bool get downloadFavoriteAlbums => _downloadFavoriteAlbums;

  /// Whether background sync may run over metered / mobile connections.
  bool get syncOnMobileData => _syncOnMobileData;

  /// Whether any sync setting differs from its default.
  bool get hasCustomSettings =>
      _downloadFavorites ||
      _downloadFavoriteAlbums ||
      _syncQuality != defaultSyncQuality ||
      _syncOnMobileData;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> init() async {
    if (kIsWeb) return;
    Log.debug("initializing song downloader...");
    _downloadFavorites =
        await _keyValue.loadBool(favoritesDownloadKey) ?? false;
    _downloadFavoriteAlbums =
        await _keyValue.loadBool(favoriteAlbumsDownloadKey) ?? false;
    _syncQuality = syncQualityFromStored(
      await _keyValue.loadString(syncQualityKey),
    );
    _syncOnMobileData =
        await _keyValue.loadBool(syncOnMobileDataKey) ?? false;
    loadSyncedCollections(await _db.managers.collectionDownloadTable.get());
    _dir = await _defaultDir();
    ensureHiddenSyncDirSync(_dir!);

    // Register callbacks immediately and finish plugin tracking + folder
    // reconciliation asynchronously behind the first frame.
    FileDownloader().registerCallbacks(
      group: _taskGroup,
      taskStatusCallback: _statusCallback,
    );
    _initFuture = _finishInitBehindFirstFrame();
    unawaited(_initFuture);
  }

  Future<void> _finishInitBehindFirstFrame() async {
    try {
      if (Platform.isAndroid) {
        final applicationSupport = await getApplicationSupportDirectory();
        await for (final file in applicationSupport.list()) {
          if (path
              .basename(file.path)
              .startsWith("com.bbflight.background_downloader")) {
            try {
              await file.delete(recursive: true);
            } catch (e, st) {
              Log.debug("could not delete legacy downloader cache", e: e, st: st);
            }
          }
        }
      }

      await FileDownloader().trackTasksInGroup(_taskGroup);

      final library = await offlineSongIds();
      await reconcileSyncFolder(library);

      for (final t
          in await _db.managers.downloadTask
              .filter(
                (f) =>
                    f.group(_taskGroup) &
                    f.type(DownloaderStorage.typeRecord) &
                    f.status.isIn([
                      TaskStatus.enqueued.name,
                      TaskStatus.running.name,
                      TaskStatus.paused.name,
                    ]),
              )
              .get()) {
        // Never downgrade a song that already reconciled as downloaded.
        if (_downloadStatus[t.taskId] == DownloadStatus.downloaded) continue;
        if (t.status == TaskStatus.running.name) {
          _downloadStatus[t.taskId] = DownloadStatus.downloading;
        } else {
          _downloadStatus[t.taskId] = DownloadStatus.enqueued;
          if (t.status == TaskStatus.paused.name) {
            _paused.add(t.taskId);
          }
        }
      }
      _notify();
    } catch (e, st) {
      Log.error("background downloader startup failed", e: e, st: st);
    }
  }

  /// Resolves the private hidden sync directory and reconciles finalized hash
  /// files against [library]. Test seam for driving startup without the
  /// background_downloader plugin.
  @visibleForTesting
  Future<void> reconcileSyncFolder(Iterable<String> library) async {
    _dir ??= await _defaultDir();
    final dir = _dir!;
    await ensureHiddenSyncDir(dir);
    if (_finalizing.isEmpty) {
      sweepOrphanSyncTmpFiles(dir);
    }
    final byHash = scanSyncedHashFiles(dir);
    _syncedFiles.clear();
    for (final id in library) {
      final filePath = byHash[syncHashFor(id)];
      if (filePath != null) {
        _syncedFiles[id] = filePath;
        _downloadStatus[id] = DownloadStatus.downloaded;
      }
    }
  }

  @override
  bool isDownloaded(String songId) =>
      _downloadStatus[songId] == DownloadStatus.downloaded;

  bool isEnqueued(String songId) =>
      _downloadStatus[songId] == DownloadStatus.enqueued;

  DownloadStatus getStatus(String songId) =>
      _downloadStatus[songId] ?? DownloadStatus.none;

  @override
  String? getPath(String songId) {
    if (kIsWeb || _dir == null || !isDownloaded(songId)) return null;
    final filePath = _syncedFiles[songId];
    if (filePath == null) return null;
    return File(filePath).existsSync() ? filePath : null;
  }

  void update([bool disableTimeout = false]) {
    if (kIsWeb) return;
    _updateDebounce?.cancel();
    if (disableTimeout) {
      unawaited(updateNow());
      return;
    }
    _updateDebounce = Timer(
      const Duration(seconds: 5),
      () => unawaited(updateNow()),
    );
  }

  Future<void> updateNow() {
    if (kIsWeb || _dir == null) return Future<void>.value();
    return _runningUpdate ??= _update();
  }

  Future<int> retryFailedDownloads() async {
    if (kIsWeb) return 0;
    _updateDebounce?.cancel();
    final retried = _failures.clearAll();
    await updateNow();
    return retried;
  }

  Future<void> _update() async {
    var changed = false;
    try {
      final pendingInit = _initFuture;
      if (pendingInit != null) await pendingInit;
      if (_disposed) return;

      Log.debug("updating download status of songs in the offline library");
      final songIds = await offlineSongIds();

      final records = await FileDownloader().database.allRecords(
        group: _taskGroup,
      );
      final recordById = {for (final r in records) r.taskId: r};

      Log.trace("canceling downloads that are no longer needed");
      await FileDownloader().cancelAll(
        tasks: records
            .where((r) => !songIds.contains(r.taskId))
            .map((r) => r.task),
      );

      final formatById = {
        for (final r in records)
          r.taskId: downloadFormatKeyOfUri(Uri.parse(r.task.url)),
      };

      final dir = _dir!;
      ensureHiddenSyncDirSync(dir);

      final idByHash = {for (final id in songIds) syncHashFor(id): id};
      final onDiskByHash = scanSyncedHashFiles(dir);

      // Drop stale files in the private hidden sync dir (either left the
      // library or stored in a different quality than currently requested).
      for (final entry in onDiskByHash.entries) {
        final hash = entry.key;
        final filePath = entry.value;
        final id = idByHash[hash];
        if (id != null && _finalizing.contains(id)) {
          songIds.remove(id);
          continue;
        }
        if (id != null && await _formatMatches(formatById[id], id)) {
          songIds.remove(id);
          if (_syncedFiles[id] != filePath ||
              _downloadStatus[id] != DownloadStatus.downloaded) {
            changed = true;
          }
          _syncedFiles[id] = filePath;
          _downloadStatus[id] = DownloadStatus.downloaded;
          continue;
        }
        var deleted = false;
        try {
          await File(filePath).delete();
          deleted = true;
        } catch (e, st) {
          Log.warn("failed to delete stale synced file $filePath", e: e, st: st);
        }
        if (deleted && id != null) {
          await FileDownloader().database.deleteRecordWithId(id);
          recordById.remove(id);
          _syncedFiles.remove(id);
          if (_downloadStatus.remove(id) != null) changed = true;
        }
      }

      // Drop in-memory entries whose files vanished from disk.
      for (final id in _syncedFiles.keys.toList()) {
        if (_finalizing.contains(id)) continue;
        if (!onDiskByHash.containsKey(syncHashFor(id))) {
          _syncedFiles.remove(id);
          if (_downloadStatus[id] == DownloadStatus.downloaded) {
            _downloadStatus.remove(id);
            changed = true;
          }
        }
      }

      final mismatchedNetworkTasks = <Task>[];
      for (final id in songIds.toList()) {
        if (_finalizing.contains(id)) {
          songIds.remove(id);
          continue;
        }
        final record = recordById[id];
        if (record != null) {
          if (record.status == TaskStatus.complete &&
              File(path.join(dir, syncStagingFilename(id))).existsSync()) {
            await finalizeDownload(id);
            if (_syncedFiles.containsKey(id)) {
              songIds.remove(id);
              changed = true;
              continue;
            }
          }
          if (record.status.isFinalState) {
            await FileDownloader().database.deleteRecordWithId(id);
            if (_downloadStatus.remove(id) != null) changed = true;
          } else if (record.task.requiresWiFi != !_syncOnMobileData) {
            mismatchedNetworkTasks.add(record.task);
            _paused.remove(id);
            if (_downloadStatus.remove(id) != null) changed = true;
          } else {
            songIds.remove(id);
          }
        }
      }
      if (mismatchedNetworkTasks.isNotEmpty) {
        await FileDownloader().cancelAll(tasks: mismatchedNetworkTasks);
        for (final task in mismatchedNetworkTasks) {
          await FileDownloader().database.deleteRecordWithId(task.taskId);
        }
      }

      if (songIds.isNotEmpty) {
        Log.debug(
          "found ${songIds.length} songs that still need to be downloaded, enqueuing...",
        );
      }

      final tasks = <DownloadTask>[];
      final taskIds = <String>[];
      final now = DateTime.now();
      final location = await _taskLocation();
      for (final id in songIds) {
        if (_failures.active(id, now)) continue;
        final Uri? uri;
        try {
          uri = await downloadUriFor(id);
        } on Object catch (e, st) {
          Log.debug("can't build download uri for song $id", e: e, st: st);
          continue;
        }
        if (uri == null) continue;
        tasks.add(_buildDownloadTask(id, uri, location));
        taskIds.add(id);
      }

      final result = await FileDownloader().enqueueAll(tasks);
      for (final i in taskIds.indexed) {
        if (result[i.$1] && !_downloadStatus.containsKey(i.$2)) {
          _downloadStatus[i.$2] = DownloadStatus.enqueued;
          changed = true;
        }
      }
      if (changed) _notify();
    } finally {
      _runningUpdate = null;
    }
  }

  DownloadTask _buildDownloadTask(
    String id,
    Uri uri,
    ({BaseDirectory base, String directory}) location,
  ) {
    return DownloadTask(
      group: _taskGroup,
      url: uri.toString(),
      httpRequestMethod: "GET",
      allowPause: true,
      baseDirectory: location.base,
      directory: location.directory,
      filename: syncStagingFilename(id),
      requiresWiFi: !_syncOnMobileData,
      taskId: id,
      updates: Updates.status,
      retries: 5,
    );
  }

  Future<Result<void>> setSyncQuality(SyncQuality quality) async {
    if (kIsWeb) return const Result.ok(null);
    if (_syncQuality == quality) return const Result.ok(null);
    try {
      await _keyValue.store(syncQualityKey, quality.name);
    } on Exception catch (e) {
      return Result.error(e);
    }
    _syncQuality = quality;
    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  Future<Result<void>> setSyncOnMobileData(bool allow) async {
    if (kIsWeb) return const Result.ok(null);
    if (_syncOnMobileData == allow) return const Result.ok(null);
    try {
      await _keyValue.store(syncOnMobileDataKey, allow);
    } on Exception catch (e) {
      return Result.error(e);
    }
    _syncOnMobileData = allow;
    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  Future<Result<void>> resetSyncSettings() async {
    if (kIsWeb) return const Result.ok(null);
    try {
      await _keyValue.store(favoritesDownloadKey, false);
      await _keyValue.store(favoriteAlbumsDownloadKey, false);
      await _keyValue.store(syncQualityKey, defaultSyncQuality.name);
      await _keyValue.store(syncOnMobileDataKey, false);
    } on Exception catch (e) {
      return Result.error(e);
    }
    _downloadFavorites = false;
    _downloadFavoriteAlbums = false;
    _syncQuality = defaultSyncQuality;
    _syncOnMobileData = false;
    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  void _onFavoritesChanged() {
    if (_downloadFavorites || _downloadFavoriteAlbums) update();
  }

  Future<Result<void>> setFavoritesDownload(bool download) async {
    if (kIsWeb) return const Result.ok(null);
    if (_downloadFavorites == download) return const Result.ok(null);
    if (download) {
      final result = await _subsonicRepo.getStarredSongs();
      switch (result) {
        case Err():
          return Result.error(result.error);
        case Ok():
      }
    }
    try {
      await _keyValue.store(favoritesDownloadKey, download);
    } on Exception catch (e) {
      return Result.error(e);
    }
    _downloadFavorites = download;
    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  Future<Result<void>> setFavoriteAlbumsDownload(bool download) async {
    if (kIsWeb) return const Result.ok(null);
    if (_downloadFavoriteAlbums == download) return const Result.ok(null);
    if (download) {
      final albumsResult = await _subsonicRepo.getAlbums(
        AlbumsSortMode.starred,
        500,
        0,
      );
      switch (albumsResult) {
        case Err():
          return Result.error(albumsResult.error);
        case Ok(:final value):
          for (final album in value) {
            if (scopeServerId(album.id) == AuthRepository.localServerId) {
              continue;
            }
            await _subsonicRepo.getAlbum(album.id);
          }
      }
    }
    try {
      await _keyValue.store(favoriteAlbumsDownloadKey, download);
    } on Exception catch (e) {
      return Result.error(e);
    }
    _downloadFavoriteAlbums = download;
    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  bool isCollectionSynced(SyncCollectionType type, String id) =>
      _syncedCollections.contains((type, id));

  @visibleForTesting
  void loadSyncedCollections(Iterable<db.CollectionDownloadTableData> rows) {
    for (final r in rows) {
      final type = SyncCollectionType.values.asNameMap()[r.type];
      if (type == null) continue;
      _syncedCollections.add((type, r.id));
    }
  }

  Future<Result<void>> setCollectionSync(
    SyncCollectionType type,
    String id,
  ) async {
    if (kIsWeb) return const Result.ok(null);
    if (_syncedCollections.contains((type, id))) {
      await _db.managers.collectionDownloadTable
          .filter((f) => f.id(id) & f.type(type.name))
          .delete();
      _syncedCollections.remove((type, id));
    } else {
      await _db.managers.collectionDownloadTable.create(
        (o) => o(id: id, type: type.name, added: DateTime.now()),
      );
      _syncedCollections.add((type, id));
    }
    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  Future<Set<String>> offlineSongIds() async {
    final songIds =
        (await (_db.select(_db.playlistSongTable, distinct: true).join([
                  innerJoin(
                    _db.playlistTable,
                    _db.playlistTable.id.equalsExp(
                      _db.playlistSongTable.playlistId,
                    ),
                  ),
                ])..where(_db.playlistTable.download.equals(true)))
                .map((t) => t.readTable(_db.playlistSongTable).songId)
                .get())
            .toSet();

    songIds.addAll(
      (await _db.managers.songDownloadTable.get()).map((r) => r.songId).toSet(),
    );

    final albumIds = _syncedCollections
        .where((c) => c.$1 == SyncCollectionType.album)
        .map((c) => c.$2)
        .toSet();
    if (_downloadFavoriteAlbums) {
      albumIds.addAll(
        (await (_db.selectOnly(_db.favoritesTable)
                  ..addColumns([_db.favoritesTable.id])
                  ..where(
                    _db.favoritesTable.type.equals(FavoriteType.album.name),
                  ))
                .map((row) => row.read(_db.favoritesTable.id))
                .get())
            .nonNulls,
      );
    }
    if (albumIds.isNotEmpty) {
      songIds.addAll(
        (await _db.managers.songTable
                .filter((f) => f.albumId.isIn(albumIds.toList()))
                .get())
            .map((r) => r.id),
      );
    }
    final artistIds = _syncedCollections
        .where((c) => c.$1 == SyncCollectionType.artist)
        .map((c) => c.$2)
        .toList();
    if (artistIds.isNotEmpty) {
      songIds.addAll(await _artistSongIds(artistIds));
    }

    if (_downloadFavorites) {
      songIds.addAll(
        (await (_db.selectOnly(_db.favoritesTable)
                  ..addColumns([_db.favoritesTable.id])
                  ..where(
                    _db.favoritesTable.type.equals(FavoriteType.song.name),
                  ))
                .map((row) => row.read(_db.favoritesTable.id))
                .get())
            .nonNulls,
      );
    }

    songIds.removeWhere(
      (id) => scopeServerId(id) == AuthRepository.localServerId,
    );
    return songIds;
  }

  Future<Set<String>> _artistSongIds(List<String> artistIds) async {
    final marks = List.generate(artistIds.length, (_) => "?").join(",");
    final rows = await _db
        .customSelect(
          'SELECT s.id AS id FROM song s, json_each(s.artists) AS a '
          "WHERE json_extract(a.value, '\$.id') IN ($marks)",
          variables: artistIds.map(Variable.withString).toList(),
          readsFrom: {_db.songTable},
        )
        .get();
    return rows.map((r) => r.read<String>('id')).toSet();
  }

  Future<SyncProgress> syncProgress() async {
    if (kIsWeb) return const SyncProgress();
    final library = await offlineSongIds();
    var downloaded = 0;
    var queued = 0;
    var downloading = 0;
    var paused = 0;
    String? inFlight;
    for (final entry in _downloadStatus.entries) {
      if (!library.contains(entry.key)) continue;
      switch (entry.value) {
        case DownloadStatus.downloaded:
          downloaded++;
        case DownloadStatus.enqueued:
          queued++;
          if (_paused.contains(entry.key)) paused++;
        case DownloadStatus.downloading:
          downloading++;
          inFlight ??= entry.key;
        case DownloadStatus.none:
          break;
      }
    }
    final now = DateTime.now();
    final failed = library.where((id) => _failures.active(id, now)).length;
    return SyncProgress(
      total: library.length,
      downloaded: downloaded,
      queued: queued,
      downloading: downloading,
      paused: paused,
      failed: failed,
      target: await _targetFor(inFlight),
    );
  }

  Future<({String title, String artist})?> _targetFor(String? id) async {
    if (id == null) return null;
    final row = await _db.managers.songTable
        .filter((f) => f.id(id))
        .getSingleOrNull();
    if (row == null) return null;
    return (title: row.title, artist: row.displayArtist);
  }

  Future<Song?> _cachedSong(String id) async {
    final row = await _db.managers.songTable
        .filter((f) => f.id(id))
        .getSingleOrNull();
    if (row == null) return null;
    return songFromDbRow(row);
  }

  Future<List<int>?> _loadCoverBytes(Song? song) async {
    if (song == null || song.coverId.isEmpty || coverBytes == null) return null;
    try {
      return await coverBytes!(song.coverId);
    } catch (e, st) {
      Log.debug("could not load cover ${song.coverId} for tagging", e: e, st: st);
      return null;
    }
  }

  void _statusCallback(TaskStatusUpdate status) {
    final id = status.task.taskId;
    final previousStatus = _downloadStatus[id];
    final wasPaused = _paused.contains(id);
    switch (status.status) {
      case TaskStatus.enqueued:
        _paused.remove(id);
        _downloadStatus[id] = DownloadStatus.enqueued;
      case TaskStatus.running:
        _paused.remove(id);
        _downloadStatus[id] = DownloadStatus.downloading;
      case TaskStatus.complete:
        _paused.remove(id);
        _failures.clear(id);
        final dir = _dir;
        final hasStaging =
            dir != null &&
            File(path.join(dir, syncStagingFilename(id))).existsSync();
        if (hasStaging) {
          // Keep status as downloading until atomic tagging + rename completes.
          _downloadStatus[id] = DownloadStatus.downloading;
          unawaited(finalizeDownload(id));
        } else {
          _downloadStatus[id] = DownloadStatus.downloaded;
        }
      case TaskStatus.notFound || TaskStatus.failed || TaskStatus.canceled:
        if (status.status != TaskStatus.canceled) {
          _failures.mark(id);
        }
        _paused.remove(id);
        _deleteStagingFile(id);
        _downloadStatus.remove(id);
      case TaskStatus.waitingToRetry || TaskStatus.paused:
        if (status.status == TaskStatus.paused) {
          _paused.add(id);
        } else {
          _paused.remove(id);
        }
        _downloadStatus[id] = DownloadStatus.enqueued;
    }
    if (previousStatus != _downloadStatus[id] ||
        wasPaused != _paused.contains(id)) {
      notifyListeners();
    }
  }

  @visibleForTesting
  void taskStatusUpdate(TaskStatusUpdate update) => _statusCallback(update);

  /// Finalizes a completed staging transfer: embeds metadata + cover art into
  /// `<dir>/<sha256(id)><ext>` atomically, removes the staging `.part` file,
  /// and marks the song [DownloadStatus.downloaded].
  @visibleForTesting
  Future<void> finalizeDownload(String id) async {
    final dir = _dir;
    if (dir == null || _finalizing.contains(id)) return;
    _finalizing.add(id);
    try {
      final staging = File(path.join(dir, syncStagingFilename(id)));
      if (!await staging.exists()) {
        if (_syncedFiles.containsKey(id)) {
          _downloadStatus[id] = DownloadStatus.downloaded;
          _notify();
        }
        return;
      }
      final song = await _cachedSong(id);
      final cover = await _loadCoverBytes(song);
      final finalPath = await writeAtomicSyncedFile(
        dir: dir,
        songId: id,
        source: staging,
        song: song,
        coverBytes: cover,
      );
      try {
        if (await staging.exists()) await staging.delete();
      } catch (e, st) {
        Log.warn("failed to remove staging file ${staging.path}", e: e, st: st);
      }
      _syncedFiles[id] = finalPath;
      _downloadStatus[id] = DownloadStatus.downloaded;
      _notify();
      Log.debug("sync finalized $id -> ${path.basename(finalPath)}");
    } catch (e, st) {
      Log.warn("failed to finalize synced file for $id", e: e, st: st);
      _failures.mark(id);
      _deleteStagingFile(id);
      _downloadStatus.remove(id);
      _notify();
    } finally {
      _finalizing.remove(id);
    }
  }

  void _deleteStagingFile(String id) {
    final dir = _dir;
    if (dir == null) return;
    final file = File(path.join(dir, syncStagingFilename(id)));
    if (file.existsSync()) {
      unawaited(
        file.delete().catchError((Object e, StackTrace st) {
          Log.debug("failed to delete staging file ${file.path}", e: e, st: st);
          return file;
        }),
      );
    }
  }

  Future<Result<void>> toggleDownload(Song song) async {
    if (kIsWeb) return const Result.ok(null);
    final row = await _db.managers.songDownloadTable
        .filter((f) => f.songId(song.id))
        .getSingleOrNull();
    if (row != null) {
      await _db.managers.songDownloadTable
          .filter((f) => f.songId(song.id))
          .delete();
      await FileDownloader().cancelTaskWithId(song.id);
      await FileDownloader().database.deleteRecordWithId(song.id);
      final syncedPath = _syncedFiles.remove(song.id);
      if (syncedPath != null) {
        final f = File(syncedPath);
        if (await f.exists()) await f.delete();
      }
      _deleteStagingFile(song.id);
      _downloadStatus.remove(song.id);
      notifyListeners();
      return const Result.ok(null);
    }
    final uri = await downloadUriFor(song.id);
    if (uri == null) {
      return Result.error(
        AppException("Can't download '${song.title}': metadata unavailable"),
      );
    }
    await _db.managers.songDownloadTable.create(
      (o) => o(songId: song.id, added: DateTime.now()),
    );
    final location = await _taskLocation();
    final enqueued = await _enqueue(_buildDownloadTask(song.id, uri, location));
    if (!enqueued) {
      await _db.managers.songDownloadTable
          .filter((f) => f.songId(song.id))
          .delete();
      return const Result.error(AppException("Failed to schedule download"));
    }
    _downloadStatus[song.id] = DownloadStatus.enqueued;
    notifyListeners();
    return const Result.ok(null);
  }

  Future<void> clear() async {
    if (kIsWeb) return;
    final pendingInit = _initFuture;
    if (pendingInit != null) await pendingInit;
    Log.debug("clearing song downloads");
    _downloadFavorites = false;
    await FileDownloader().cancelAll(group: _taskGroup);
    await FileDownloader().database.deleteAllRecords(group: _taskGroup);
    _downloadStatus.clear();
    _syncedFiles.clear();
    _finalizing.clear();
    _paused.clear();
    _syncedCollections.clear();
    _failures.clearAll();
    _notify();
    final dir = _dir;
    if (dir == null) return;
    try {
      final directory = Directory(dir);
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
      ensureHiddenSyncDirSync(dir);
    } catch (e, st) {
      Log.warn("failed to clear hidden sync directory $dir", e: e, st: st);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _updateDebounce?.cancel();
    _favorites.removeListener(_onFavoritesChanged);
    if (_ownsClient) _client.close();
    super.dispose();
  }

  Future<({DownloadMode mode, Map<String, String> params})?> _wantedFormat(
    String id,
  ) async {
    if (_syncQuality == SyncQuality.best) {
      return (mode: DownloadMode.plain, params: const <String, String>{});
    }
    return _localFormat(id);
  }

  Future<Uri?> downloadUriFor(String id, {DownloadChoice? choice}) async {
    if (scopeServerId(id) == AuthRepository.localServerId) return null;
    if (choice != null) {
      return _downloadUri(id, choice.mode, choice.params);
    }
    final wanted = await _wantedFormat(id);
    if (wanted != null) {
      return _downloadUri(id, wanted.mode, wanted.params);
    }
    final result = await _subsonicRepo.getSong(id);
    switch (result) {
      case Err():
        Log.debug("can't resolve metadata for song $id");
        return null;
      case Ok():
    }
    final song = result.value;
    final fmt = determineDownloadMode(
      song.contentType,
      song.bitRate,
      suffix: song.suffix,
    );
    return _downloadUri(id, fmt.mode, fmt.params);
  }

  Future<bool> _formatMatches(String? storedKey, String id) async {
    if (storedKey == null) return true;
    final wanted = await _wantedFormat(id);
    if (wanted == null) return true;
    return downloadFormatKey(mode: wanted.mode, params: wanted.params) ==
        storedKey;
  }

  Uri _downloadUri(String id, DownloadMode mode, Map<String, String> params) {
    final serverId = scopeServerId(id) ?? _auth.activeServerId;
    final con = serverId != null ? _auth.connectionFor(serverId) : _auth.con;
    final query = _subsonic.generateQuery({
      "id": [scopeRawId(id)],
      ...params.map((k, v) => MapEntry(k, [v])),
    }, con.auth);
    return Uri.parse(
      '${con.baseUri}/rest/${mode == DownloadMode.stream ? "stream" : "download"}${Uri(queryParameters: query)}',
    );
  }

  Future<Result<void>> saveToDisk(Song song) async {
    final result = await saveWithChoice(song, defaultDownloadChoice(song));
    return switch (result) {
      Ok() => const Result.ok(null),
      Err(:final error) => Result.error(error),
    };
  }

  Future<Result<String>> downloadToFile(Song song) {
    if (kIsWeb) {
      return Future.value(
        const Result.error(
          AppException("Saving files is not supported on this platform"),
        ),
      );
    }
    return saveWithChoice(song, defaultDownloadChoice(song));
  }

  /// Exports [song] in [choice]'s format with embedded metadata and cover art
  /// on both native and web platforms. No row is recorded and the offline
  /// library is untouched.
  Future<Result<String>> saveWithChoice(
    Song song,
    DownloadChoice choice, {
    DownloadProgress? onProgress,
    DownloadCancellation? cancellation,
  }) async {
    final uri = await downloadUriFor(song.id, choice: choice);
    if (uri == null) {
      return Result.error(
        AppException("Can't download '${song.title}': metadata unavailable"),
      );
    }
    final filename = downloadFilenameForChoice(song, choice);
    final mimeType = choice.mode == DownloadMode.stream
        ? "audio/mpeg"
        : song.contentType ?? "application/octet-stream";
    final cover = await _loadCoverBytes(song);

    Uint8List tagBytes(Uint8List raw) {
      try {
        return embedSongTagsBytes(
          raw,
          song,
          extension: choice.extension,
          coverBytes: cover,
        );
      } catch (e, st) {
        Log.debug("failed to embed tags for export ${song.id}", e: e, st: st);
        return raw;
      }
    }

    if (kIsWeb) {
      final result = await _saveUrl(
        url: uri.toString(),
        filename: filename,
        mimeType: mimeType,
        onProgress: onProgress,
        cancellation: cancellation,
        transformBytes: tagBytes,
      );
      return switch (result) {
        Ok() => const Result.ok(""),
        Err(:final error) => Result.error(error),
      };
    }

    try {
      final response = await _client.send(http.Request("GET", uri));
      if (response.statusCode != 200) {
        return Result.error(ServerException(response.statusCode));
      }
      final total = response.contentLength ?? choice.sizeBytes;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      onProgress?.call(0, total);
      await for (final chunk in response.stream) {
        if (cancellation?.isCanceled ?? false) {
          return const Result.error(CanceledException());
        }
        builder.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      final raw = builder.takeBytes();
      final ext = choice.extension;
      final coverCopy = cover == null ? null : Uint8List.fromList(cover);
      final tagged = await Isolate.run(
        () => _tagExportBytes(raw, song, ext, coverCopy),
      );
      return await _saveBytes(
        filename: filename,
        mimeType: mimeType,
        bytes: tagged,
      );
    } catch (e) {
      if (cancellation?.isCanceled ?? false) {
        return const Result.error(CanceledException());
      }
      return Result.error(AppException("Download failed: $e"));
    }
  }
}

Uint8List _tagExportBytes(
  Uint8List raw,
  Song song,
  String extension,
  Uint8List? coverBytes,
) {
  try {
    return embedSongTagsBytes(
      raw,
      song,
      extension: extension,
      coverBytes: coverBytes,
    );
  } catch (_) {
    return raw;
  }
}

Future<({DownloadMode mode, Map<String, String> params})?> _localSongFormat(
  db.Database database,
  String id,
) async {
  final row = await database.managers.songTable
      .filter((f) => f.id(id))
      .getSingleOrNull();
  if (row == null || row.contentType == null) {
    return null;
  }
  return determineDownloadMode(row.contentType, row.bitRate);
}
