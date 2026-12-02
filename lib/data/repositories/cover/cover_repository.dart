/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_connectivity.dart';
import 'package:crossonic/data/repositories/cover/cover_image_provider.dart';
import 'package:crossonic/data/repositories/cover/web_helper.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:drift/drift.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    hide FileSystem;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

abstract class LocalCoverReader {
  Future<Uint8List?> readCoverBytes(String coverId, int size);
}

/// Supplies cover bytes for cover ids owned by the local library, so browsing
/// works without any server to fetch them from.
typedef LocalCoverProvider = Future<Uint8List?> Function(
  String coverId,
  int size,
);

class CoverRepository extends BaseCacheManager
    implements LocalCoverStore, LocalCoverReader {
  final AuthRepository _auth;
  final Database _db;

  /// The local library's cover bytes, keyed by scoped cover id.
  final LocalCoverProvider? localProvider;

  /// On web there is no cache directory to survive a reload, so the bytes live
  /// in the row instead. Injectable so a VM test can exercise the web mode.
  final bool persistBytesInRow;

  /// Every cache file access goes through this, so tests can swap in a memory
  /// filesystem while production keeps the real one.
  final FileSystem fs;

  late final WebHelper _webHelper;

  /// Re-runs failed cover loads once connectivity returns.
  late final CoverRetryBus retryBus;

  final Map<String, FileInfo> _memCache = {};

  static String getKey(String id, int resolution) {
    return "$id\t$resolution";
  }

  CoverRepository({
    required AuthRepository authRepository,
    required SubsonicRepository subsonicRepository,
    required Database database,
    this.localProvider,
    bool? persistBytesInRow,
    FileSystem? fs,
    ConnectivitySource? connectivity,
  }) : _auth = authRepository,
       _db = database,
       persistBytesInRow = persistBytesInRow ?? kIsWeb,
       fs = fs ?? (kIsWeb ? MemoryFileSystem() : const LocalFileSystem()) {
    _webHelper = WebHelper(
      subsonic: subsonicRepository,
      db: database,
      coverRepo: this,
      localProvider: localProvider,
    );
    retryBus = CoverRetryBus(connectivity ?? SystemConnectivitySource());
    if (kIsWeb) return;
    _auth.addListener(_onAuthChanged);
    // Both are startup side tasks: a disposed database (app shutdown, test
    // teardown) must end them quietly instead of throwing out of an
    // unawaited future.
    _onAuthChanged().catchError(
      (Object e) => Log.debug('skipped startup cover auth sync: $e'),
    );
    _cleanup().catchError(
      (Object e) => Log.debug('skipped startup cover cache sweep: $e'),
    );
  }

  Future<void> downloadCovers(Iterable<String?> coverIds) async {
    if (kIsWeb) return;
    coverIds = coverIds.where((id) => id != null);
    if (coverIds.isEmpty) return;
    Log.debug("explicitly requested download of ${coverIds.length} covers");
    await Future.wait(
      coverIds.map((id) async {
        try {
          if (await cacheFileExists(id!, 1024)) return;
          await downloadFile(getKey(id, 1024));
        } on Object catch (e, st) {
          Log.warn(
            "failed to download cover $id",
            e: SubsonicService.sanitizeText(e.toString()),
            st: st,
          );
        }
      }),
    );
  }

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) async {
    key = _urlToKey(url);
    Log.trace("download cover: $key");
    final fileResponse = await _webHelper
        .downloadFile(_idFromKey(key), _sizeFromKey(key))
        .firstWhere((r) => r is FileInfo);
    _memCache[key] = fileResponse as FileInfo;
    ensureCleanupScheduled();
    return fileResponse;
  }

  @override
  Future<void> emptyCache() async {
    Log.debug("clearing cover cache...");
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _memCache.clear();
    // on web the rows are the cache, so they must go as well.
    await _db.managers.coverCacheTable.delete();
    if (!persistBytesInRow) {
      final cacheDir = await _cacheDir();
      if (await cacheDir.exists()) {
        await cacheDir.delete(recursive: true);
      }
    }
    imageCache.clear();
    imageCache.clearLiveImages();
  }

  @override
  @Deprecated('Prefer to use the new getFileStream method')
  Stream<FileInfo> getFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) {
    key = _urlToKey(url);
    return getFileStream(
      url,
      key: key,
      withProgress: false,
    ).where((r) => r is FileInfo).cast<FileInfo>();
  }

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    key = _urlToKey(key);
    Log.trace("loading cover from cache: $key");

    final id = _idFromKey(key);
    final size = _sizeFromKey(key);

    final cachedObj = _memCache[key];
    if (cachedObj != null && cachedObj.validTill.isAfter(DateTime.now())) {
      // the OS can delete cache files under memory pressure: a memCache entry
      // alone is not proof the bytes are still there.
      if (await _fileReadable(cachedObj.file)) return cachedObj;
      _memCache.remove(key);
      await _db.managers.coverCacheTable
          .filter((f) => f.coverId(id) & f.size(size))
          .delete();
      return null;
    }

    final obj = await _db.managers.coverCacheTable
        .filter((f) => f.coverId(id) & f.size(size))
        .getSingleOrNull();
    final ready = await cacheFileIsReady(obj);
    if (!ready) {
      Log.trace("cache file not ready, returning null...");
      return null;
    }
    final file = await cacheFile(id, size);
    if (persistBytesInRow && !await file.exists()) {
      final bytes = obj!.bytes;
      if (bytes == null) return null;
      await _writeCacheFile(file, bytes);
    }
    final info = FileInfo(file, FileSource.Cache, obj!.validTill, key);
    _memCache[key] = info;
    return info;
  }

  @override
  Future<FileInfo?> getFileFromMemory(String key) {
    Log.trace("getFileFromMemory called, redirecting to getFileFromCache");
    return getFileFromCache(key);
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    key = _urlToKey(url);
    Log.trace("cover file stream requested: $key");
    final streamController = StreamController<FileResponse>();
    _pushFileToStream(streamController, key, withProgress);
    return streamController.stream;
  }

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    key = _urlToKey(url);
    Log.trace("get single cover file: $key");
    final cacheFile = await getFileFromCache(key);
    if (cacheFile != null && cacheFile.validTill.isAfter(DateTime.now())) {
      return cacheFile.file;
    }
    return (await downloadFile(url, key: key, authHeaders: headers)).file;
  }

  @override
  Future<File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) {
    key = _urlToKey(url);
    throw UnimplementedError("not implemented");
  }

  @override
  Future<File> putFileStream(
    String url,
    Stream<List<int>> source, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) {
    key = _urlToKey(url);
    throw UnimplementedError("not implemented");
  }

  @override
  Future<void> removeFile(String key) async {
    key = _urlToKey(key);
    Log.trace("removing cover file: $key");
    _memCache.remove(key);
    final id = _idFromKey(key);
    final size = _sizeFromKey(key);
    await _db.managers.coverCacheTable
        .filter((f) => f.coverId(id) & f.size(size))
        .delete();
    final file = await cacheFile(id, size);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> putCover(
    String coverId,
    List<int> bytes, {
    int size = 1024,
  }) async {
    final file = await cacheFile(coverId, size);
    await _writeCacheFile(file, bytes);
    final now = DateTime.now();
    await _db
        .into(_db.coverCacheTable)
        .insertOnConflictUpdate(
          CoverCacheTableCompanion.insert(
            coverId: coverId,
            size: size,
            fileFullyWritten: true,
            downloadTime: now,
            validTill: now.add(const Duration(days: 3650)),
            fileSizeKB: max(1, bytes.length ~/ 1000),
            bytes: persistBytesInRow
                ? Value(Uint8List.fromList(bytes))
                : const Value.absent(),
          ),
        );
  }

  @visibleForTesting
  void overrideCacheDir(String path) {
    _cacheDirPath = path;
  }

  Future<File> loadCoverFile(String coverId, int size) async {
    final key = getKey(coverId, size);
    final cached = await getFileFromCache(key);
    // the row can survive while its file is gone; never hand back a dead handle
    if (cached == null || !await _fileReadable(cached.file)) {
      return (await downloadFile(key)).file;
    }
    if (!cached.validTill.isAfter(DateTime.now())) {
      unawaited(_refreshCover(coverId, key));
    }
    return cached.file;
  }

  @override
  Future<Uint8List?> readCoverBytes(String coverId, int size) async {
    final entry = await _db.managers.coverCacheTable
        .filter((f) => f.coverId(coverId) & f.size(size))
        .getSingleOrNull();
    if (!await cacheFileIsReady(entry)) return null;
    final file = await cacheFile(coverId, size);
    try {
      return await file.readAsBytes();
    } on Object {
      return null;
    }
  }

  /// The single source of cover bytes used by the image provider: cache first,
  /// then download. On web the in-memory file handle is empty after a reload,
  /// so it is hydrated from the row.
  Future<Uint8List?> loadCoverBytes(String coverId, int size) async {
    final key = getKey(coverId, size);
    final cached = await getFileFromCache(key);
    if (cached != null) {
      try {
        return await cached.file.readAsBytes();
      } on Object {
        // fall through to the download below
      }
      _memCache.remove(key);
    }
    try {
      final info = await downloadFile(key);
      return await info.file.readAsBytes();
    } on Object catch (e, st) {
      Log.debug(
        "failed to load cover bytes $key",
        e: SubsonicService.sanitizeText(e.toString()),
        st: st,
      );
      return null;
    }
  }

  Future<bool> _fileReadable(File file) async {
    if (!await file.exists()) return false;
    try {
      await file.readAsBytes();
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _writeCacheFile(File file, List<int> bytes) async {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  }

  Future<void> _refreshCover(String coverId, String key) async {
    try {
      final info = await downloadFile(key);
      // a failed download can fall back to a resized local copy
      if (info.source != FileSource.Online ||
          info.statusCode == io.HttpStatus.notModified) {
        return;
      }
    } on HttpExceptionWithStatus catch (e) {
      if (e.statusCode != 404) return;
      await removeFile(key);
    } on Object catch (_) {
      return;
    }
    CoverImageProvider.evictCover(coverId);
  }

  Future<void> invalidateCover(String coverId) async {
    if (kIsWeb) return;
    Log.trace("removing all cache objects for cover: $coverId");
    _memCache.removeWhere((key, value) => key.startsWith(coverId));
    await _db.managers.coverCacheTable
        .filter((f) => f.coverId(coverId))
        .delete();
    final dir = await _cacheDir();
    if (await dir.exists()) {
      final encodedId = base64UrlCodec.encode(coverId);
      final filePrefix = "$encodedId-";
      await dir.list(followLinks: false).forEach((entry) async {
        if (path.basename(entry.path).startsWith(filePrefix)) {
          try {
            await entry.delete();
          } catch (_) {}
        }
      });
    }
  }

  Future<void> _pushFileToStream(
    StreamController<dynamic> streamController,
    String key,
    bool withProgress,
  ) async {
    FileInfo? cacheFile;
    try {
      cacheFile = await getFileFromCache(key);
      if (cacheFile != null) {
        Log.trace("cover file for $key found in cache, pushing to stream...");
        streamController.add(cacheFile);
        withProgress = false;
      }
    } on Object catch (e) {
      Log.warn("failed to load cached file for $key with error:\n$e");
    }
    if (cacheFile != null) {
      // a stale or vanished file must download, but its bytes should still be
      // sent if the server answers not modified
      if (!await _fileReadable(cacheFile.file)) {
        cacheFile = null;
        _memCache.remove(key);
      }
    }
    if (cacheFile == null || cacheFile.validTill.isBefore(DateTime.now())) {
      if (cacheFile == null) _memCache.remove(key);
      try {
        Log.trace(
          "cover file for $key does not exist or is no longer valid, downloading latest version...",
        );
        await for (final response in _webHelper.downloadFile(
          _idFromKey(key),
          _sizeFromKey(key),
        )) {
          if (response is DownloadProgress && withProgress) {
            streamController.add(response);
          }
          if (response is FileInfo) {
            _memCache[key] = response;
            streamController.add(response);
          }
        }
        ensureCleanupScheduled();
      } on Object catch (e, st) {
        Log.debug(
          "failed to download cover file $key",
          e: SubsonicService.sanitizeText(e.toString()),
          st: st,
        );
        if (cacheFile == null && streamController.hasListener) {
          streamController.addError(e);
        }

        if (cacheFile != null &&
            e is HttpExceptionWithStatus &&
            e.statusCode == 404) {
          if (streamController.hasListener) {
            streamController.addError(e);
          }
          await removeFile(key);
        }
      }
    }
    Log.trace("closing cover file stream for $key");
    streamController.close();
  }

  Future<void> _onAuthChanged() async {
    if (!_auth.isAuthenticated) {
      if (!_auth.hasServer) {
        // The local-first state: the user never logged in, the local library is
        // the only source and its covers live in this cache. Wiping it here
        // would empty the library's artwork on every start.
        return;
      }
      Log.trace("user not authenticated, calling emptyCache()");
      await emptyCache();
    }
  }

  String _urlToKey(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.pathSegments.isEmpty ||
        uri.pathSegments.last != "getCoverArt") {
      return url;
    }
    final String? id = uri.queryParameters["id"];
    final String size = uri.queryParameters["size"] ?? "512";
    if (id == null) return url;
    return "$id\t$size";
  }

  String _idFromKey(String key) {
    final parts = key.split("\t");
    if (parts.length != 2) {
      throw ArgumentError("invalid key: $key");
    }
    return parts[0];
  }

  int _sizeFromKey(String key) {
    final parts = key.split("\t");
    if (parts.length != 2) {
      throw ArgumentError("invalid key");
    }
    return int.parse(parts[1]);
  }

  Timer? _cleanupTimer;

  Future<void> _cleanup() async {
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    // web has no cache directory to sweep; its rows are the cache.
    if (persistBytesInRow) return;
    Log.trace("Cleaning cover cache...");
    final startTime = DateTime.now();
    // delete old unfinished files
    final incompleteFiles = await _db.managers.coverCacheTable
        .filter(
          (f) =>
              f.fileFullyWritten.isFalse() &
              f.downloadTime.isBefore(
                startTime.subtract(const Duration(seconds: 30)),
              ),
        )
        .get();
    if (incompleteFiles.isNotEmpty) {
      for (final entry in incompleteFiles) {
        _memCache.remove(getKey(entry.coverId, entry.size));
        final file = await cacheFile(entry.coverId, entry.size);
        try {
          await file.delete();
        } catch (_) {}
      }
      await _db.managers.coverCacheTable
          .filter(
            (f) =>
                f.fileFullyWritten.isFalse() &
                f.downloadTime.isBefore(
                  startTime.subtract(const Duration(seconds: 30)),
                ),
          )
          .delete();
      Log.debug(
        "Deleted ${incompleteFiles.length} old incomplete cover cache files.",
      );
    }

    final cacheDir = await _cacheDir();
    if (!await cacheDir.exists()) {
      return;
    }

    // emptyCache() deletes the cache directory, and it can run concurrently
    // with this sweep (a logout at app start). A vanished directory ends the
    // sweep instead of throwing out of an unawaited startup future.
    Future<List<io.FileSystemEntity>> listCache() async {
      try {
        return await (await _cacheDir())
            .list(recursive: false, followLinks: false)
            .toList();
      } catch (_) {
        return const [];
      }
    }

    int deleted = 0;
    final dbCoverCount = await _db.managers.coverCacheTable.count();
    final coverFileCount = (await listCache()).length;
    if (dbCoverCount < coverFileCount) {
      for (final file in await listCache()) {
        if (file is! io.File) continue;
        final parts = path.basename(file.path).split("-");
        if (parts.length < 2) {
          await file.delete();
          deleted++;
          continue;
        }
        try {
          final size = int.parse(parts.last);
          final id = base64UrlCodec.decode(
            parts.take(parts.length - 1).join("-"),
          );
          final exists = await _db.managers.coverCacheTable
              .filter((f) => f.coverId(id) & f.size(size))
              .exists();
          if (!exists) {
            await file.delete();
            deleted++;
            continue;
          }
        } catch (_) {
          await file.delete();
          deleted++;
          continue;
        }
      }
      Log.debug("Deleted $deleted cover cache files not found in DB.");
    }

    deleted = 0;
    int totalSizeKB;
    while (true) {
      totalSizeKB =
          (await (_db.selectOnly(_db.coverCacheTable)
                ..addColumns([_db.coverCacheTable.fileSizeKB.sum()]))
              .map((row) => row.read(_db.coverCacheTable.fileSizeKB.sum()))
              .getSingleOrNull()) ??
          0;
      if (totalSizeKB < _mBToKB(1000)) {
        if (deleted == 0) {
          Log.debug(
            "Total cover cache size: ${_formatKBSizeInMB(totalSizeKB)} MB < 1000 MB -> skipping cleanup",
          );
        }
        break;
      }
      Log.debug("Total cover cache size: ${_formatKBSizeInMB(totalSizeKB)} MB");

      // covers referenced by a song in a downloaded playlist must be kept.
      final downloadedRef = _db.selectOnly(_db.songTable)
        ..addColumns([_db.songTable.id])
        ..join([
          innerJoin(
            _db.playlistSongTable,
            _db.playlistSongTable.songId.equalsExp(_db.songTable.id),
          ),
          innerJoin(
            _db.playlistTable,
            _db.playlistTable.id.equalsExp(_db.playlistSongTable.playlistId),
          ),
        ])
        ..where(
          _db.songTable.coverId.equalsExp(_db.coverCacheTable.coverId) &
              _db.playlistTable.download,
        );

      final select = _db.select(_db.coverCacheTable)
        ..where(
          (f) =>
              f.fileFullyWritten &
              f.downloadTime.isSmallerThanValue(
                startTime.subtract(const Duration(minutes: 10)),
              ) &
              notExistsQuery(downloadedRef),
        )
        ..orderBy([(o) => OrderingTerm.asc(o.downloadTime)])
        ..limit(
          min(max(((totalSizeKB - _mBToKB(1000)) / 50).round(), 10), 300),
        );
      final oldFiles = await select.get();

      if (oldFiles.isEmpty) {
        Log.debug("No more viable cache files found to clean.");
        break;
      }

      for (final entry in oldFiles) {
        await removeFile(getKey(entry.coverId, entry.size));
      }

      deleted += oldFiles.length;
    }
    if (deleted > 0) {
      Log.debug(
        "Deleted $deleted old cover cache files. New cache size: ${_formatKBSizeInMB(totalSizeKB)} MB",
      );
    }
    _memCache.removeWhere(
      (key, value) => value.validTill.isBefore(DateTime.now()),
    );
  }

  void ensureCleanupScheduled() {
    if (_cleanupTimer != null || persistBytesInRow) return;
    Log.debug("Scheduling cover cache cleanup in 15 min.");
    _cleanupTimer = Timer(const Duration(minutes: 15), () => _cleanup());
  }

  int _mBToKB(int mb) {
    return mb * 1000;
  }

  String _formatKBSizeInMB(int kb) {
    return (kb / 1000).toStringAsFixed(2);
  }

  @override
  Future<void> dispose() async {
    _auth.removeListener(_onAuthChanged);
    retryBus.dispose();
  }

  String? _cacheDirPath;

  Future<Directory> _cacheDir() async {
    _cacheDirPath ??= path.join(
      (await getApplicationCacheDirectory()).path,
      "covers",
    );
    return fs.directory(_cacheDirPath!);
  }

  static final base64UrlCodec = utf8.fuse(base64Url);

  Future<File> cacheFile(String id, int size) async {
    final dir = await _cacheDir();
    final encodedId = base64UrlCodec.encode(id);
    return fs.file(path.join(dir.path, "$encodedId-$size"));
  }

  Future<bool> cacheFileIsReady(CoverCacheTableData? obj) async {
    if (obj == null || !obj.fileFullyWritten) return false;
    if (persistBytesInRow) return obj.bytes != null;
    return cacheFileExists(obj.coverId, obj.size);
  }

  Future<bool> cacheFileExists(String coverId, int size) async {
    if (persistBytesInRow) {
      final entry = await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .getSingleOrNull();
      final exists = entry != null && entry.bytes != null;
      if (!exists) {
        _memCache.remove(getKey(coverId, size));
        await _db.managers.coverCacheTable
            .filter((f) => f.coverId(coverId) & f.size(size))
            .delete();
      }
      return exists;
    }
    File f = await cacheFile(coverId, size);
    final exists = await f.exists();
    if (!exists) {
      _memCache.remove(getKey(coverId, size));
      await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .delete();
      return false;
    }
    return true;
  }
}
