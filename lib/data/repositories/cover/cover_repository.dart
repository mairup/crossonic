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
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/cover/cover_connectivity.dart';
import 'package:crossonic/data/repositories/cover/cover_image_provider.dart';
import 'package:crossonic/data/repositories/cover/web_helper.dart';
import 'package:crossonic/data/repositories/local_library/local_cover_store.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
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

  /// Per-cover content generation: bumped every time [putCover] replaces the
  /// bytes behind an id. [CoverImageProvider] carries the generation in its
  /// equality, so a widget that rebuilt after a replacement resolves a
  /// different provider and re-loads the new bytes instead of keeping the
  /// stale decoded frame the image cache already handed it.
  final Map<String, int> _coverGenerations = {};

  /// The content generation of [coverId]: 0 until its bytes were stored.
  int coverGeneration(String coverId) => _coverGenerations[coverId] ?? 0;

  void _bumpGeneration(String coverId) {
    _coverGenerations[coverId] = (_coverGenerations[coverId] ?? 0) + 1;
  }

  Set<String> _authenticatedServerIds = {};
  bool _wasAuthenticated = false;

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
    final initialServers = _currentAuthenticatedRemoteServerIds();
    if (initialServers != null) {
      _authenticatedServerIds = initialServers;
    } else {
      _wasAuthenticated = _tryIsAuthenticated();
    }
    _auth.addListener(_onAuthChanged);
    // Startup side task: a disposed database (app shutdown, test teardown)
    // must end quietly instead of throwing out of an unawaited future.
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
    final cacheDir = await _cacheDir();
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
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

    final cachedObj = ignoreMemCache ? null : _memCache[key];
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
    if (persistBytesInRow && !await _fileReadable(file)) {
      final bytes = obj!.bytes;
      if (bytes == null || bytes.isEmpty) return null;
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
    bool evict = true,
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
    // the bytes behind the id changed: bump before evicting, so a rebuild
    // racing the eviction already resolves a new provider and misses the
    // cache instead of being served the old entry one last time. The
    // scoped-local mirror of an unscoped id bumps with it, matching the
    // eviction pair below.
    _bumpGeneration(coverId);
    if (scopeServerId(coverId) == null) {
      _bumpGeneration(scopeId(AuthRepository.localServerId, coverId));
    }
    if (evict) {
      await _evictStaleVariants(coverId, keepSize: size);
      if (scopeServerId(coverId) == null) {
        await _evictStaleVariants(
          scopeId(AuthRepository.localServerId, coverId),
        );
      }
    }
  }

  /// Whether [coverId] resolves to readable bytes right now, checking the
  /// scoped and unscoped spellings of a local id. Used by the scanner to tell
  /// a live cover from a row whose cache file was evicted.
  @override
  Future<bool> hasReadyCover(String coverId) async {
    final ids = <String>{coverId};
    final serverId = scopeServerId(coverId);
    if (serverId == null) {
      ids.add(scopeId(AuthRepository.localServerId, coverId));
    } else if (serverId == AuthRepository.localServerId) {
      ids.add(scopeRawId(coverId));
    }
    final rows = await _db.managers.coverCacheTable
        .filter((f) => f.coverId.isIn(ids.toList()))
        .get();
    for (final row in rows) {
      if (await cacheFileIsReady(row)) return true;
    }
    return false;
  }

  Future<void> _evictStaleVariants(String id, {int? keepSize}) async {
    _memCache.removeWhere((key, _) => key.startsWith("$id\t"));
    final staleRows = await _db.managers.coverCacheTable
        .filter(
          (f) => keepSize != null
              ? f.coverId(id) & f.size.not(keepSize)
              : f.coverId(id),
        )
        .get();
    if (staleRows.isNotEmpty) {
      await _db.managers.coverCacheTable
          .filter(
            (f) => keepSize != null
                ? f.coverId(id) & f.size.not(keepSize)
                : f.coverId(id),
          )
          .delete();
      for (final row in staleRows) {
        final f = await cacheFile(row.coverId, row.size);
        try {
          if (await f.exists()) {
            await f.delete();
          }
        } catch (_) {}
      }
    }
    CoverImageProvider.evictCover(id);
  }

  @visibleForTesting
  void overrideCacheDir(String path) {
    _cacheDirPath = path;
  }

  Future<File> loadCoverFile(String coverId, int size) async {
    final key = getKey(coverId, size);
    final cached = await getFileFromCache(key);
    if (cached == null) {
      return (await downloadFile(key)).file;
    }
    if (!cached.validTill.isAfter(DateTime.now())) {
      unawaited(_refreshCover(coverId, key));
    }
    return cached.file;
  }

  Future<Uint8List?> _readEntryBytes(CoverCacheTableData? entry) async {
    if (!await cacheFileIsReady(entry)) return null;
    final file = await cacheFile(entry!.coverId, entry.size);
    if (await file.exists()) {
      try {
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) return bytes;
      } on Object {
        // fall through to row bytes on web
      }
    }
    if (persistBytesInRow && entry.bytes != null && entry.bytes!.isNotEmpty) {
      return entry.bytes;
    }
    return null;
  }

  @override
  Future<Uint8List?> readCoverBytes(String coverId, int size) async {
    final exact = await _db.managers.coverCacheTable
        .filter((f) => f.coverId(coverId) & f.size(size))
        .getSingleOrNull();
    final exactBytes = await _readEntryBytes(exact);
    if (exactBytes != null) return exactBytes;

    final serverId = scopeServerId(coverId);
    final isLocal = serverId == AuthRepository.localServerId;
    if (!isLocal && serverId != null) {
      return null;
    }

    final lookupIds = <String>[
      coverId,
      if (isLocal) scopeRawId(coverId),
      if (serverId == null) scopeId(AuthRepository.localServerId, coverId),
    ];

    if (lookupIds.length > 1) {
      final altExact = await _db.managers.coverCacheTable
          .filter((f) => f.coverId(lookupIds[1]) & f.size(size))
          .getSingleOrNull();
      final altBytes = await _readEntryBytes(altExact);
      if (altBytes != null) return altBytes;
    }

    final larger = await _db.managers.coverCacheTable
        .filter((f) => f.coverId.isIn(lookupIds) & f.size.isBiggerThan(size))
        .orderBy((o) => o.size.asc())
        .get();
    for (final row in larger) {
      final bytes = await _readEntryBytes(row);
      if (bytes != null) return bytes;
    }

    final smaller = await _db.managers.coverCacheTable
        .filter((f) => f.coverId.isIn(lookupIds) & f.size.isSmallerThan(size))
        .orderBy((o) => o.size.desc())
        .get();
    for (final row in smaller) {
      final bytes = await _readEntryBytes(row);
      if (bytes != null) return bytes;
    }
    return null;
  }

  /// The single source of cover bytes used by the image provider: cache first,
  /// then download. On web the in-memory file handle is empty after a reload,
  /// so it is hydrated from the row.
  Future<Uint8List?> loadCoverBytes(String coverId, int size) async {
    final key = getKey(coverId, size);
    final cached = await getFileFromCache(key);
    if (cached != null) {
      try {
        final bytes = await cached.file.readAsBytes();
        if (bytes.isNotEmpty) {
          if (!cached.validTill.isAfter(DateTime.now())) {
            unawaited(_refreshCover(coverId, key));
          }
          return bytes;
        }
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
    try {
      return await file.length() > 0;
    } on FileSystemException {
      return false;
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
    Log.trace("removing all cache objects for cover: $coverId");
    _memCache.removeWhere((key, value) => key.startsWith("$coverId\t"));
    await _db.managers.coverCacheTable
        .filter((f) => f.coverId(coverId))
        .delete();
    final dir = await _cacheDir();
    if (await dir.exists()) {
      final encodedId = base64UrlCodec.encode(coverId);
      final filePrefix = "$encodedId-";
      await for (final entry in dir.list(followLinks: false)) {
        if (path.basename(entry.path).startsWith(filePrefix)) {
          try {
            await entry.delete();
          } catch (_) {}
        }
      }
    }
    CoverImageProvider.evictCover(coverId);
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

  List<ServerConfig>? _tryAuthServers() {
    try {
      return _auth.servers;
    } on Object {
      return null;
    }
  }

  bool _tryIsAuthenticated() {
    try {
      return _auth.isAuthenticated;
    } on Object {
      return false;
    }
  }

  Set<String>? _currentAuthenticatedRemoteServerIds() {
    final servers = _tryAuthServers();
    if (servers == null) return null;
    final ids = <String>{};
    for (final server in servers) {
      if (server.isLocal) continue;
      try {
        if (_auth.isServerAuthenticated(server.id)) {
          ids.add(server.id);
        }
      } on Object {
        return null;
      }
    }
    return ids;
  }

  bool _isRemoteCoverId(String coverId) {
    final serverId = scopeServerId(coverId);
    return serverId != null && serverId != AuthRepository.localServerId;
  }

  Future<void> _clearCoversMatching(bool Function(String coverId) match) async {
    final evictedCoverIds = <String>{};
    _memCache.removeWhere((key, _) {
      final id = _idFromKey(key);
      if (!match(id)) return false;
      evictedCoverIds.add(id);
      return true;
    });
    final allRows = await _db.managers.coverCacheTable.get();
    final matchingIds = <String>{};
    for (final row in allRows) {
      if (match(row.coverId)) {
        matchingIds.add(row.coverId);
        evictedCoverIds.add(row.coverId);
      }
    }
    if (matchingIds.isNotEmpty) {
      await _db.managers.coverCacheTable
          .filter((f) => f.coverId.isIn(matchingIds))
          .delete();
    }
    final dir = await _cacheDir();
    if (await dir.exists()) {
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is! File) continue;
        final parts = path.basename(entry.path).split("-");
        if (parts.length < 2) continue;
        try {
          final id = base64UrlCodec.decode(
            parts.take(parts.length - 1).join("-"),
          );
          if (match(id)) {
            evictedCoverIds.add(id);
            await entry.delete();
          }
        } catch (_) {}
      }
    }
    for (final coverId in evictedCoverIds) {
      CoverImageProvider.evictCover(coverId);
    }
  }

  Future<void> _onAuthChanged() async {
    final currentServers = _currentAuthenticatedRemoteServerIds();
    if (currentServers != null) {
      final removed = _authenticatedServerIds.difference(currentServers);
      _authenticatedServerIds = currentServers;
      if (removed.isEmpty) return;
      Log.trace("servers logged out ($removed), clearing their cover cache");
      await _clearCoversMatching(
        (coverId) => removed.contains(scopeServerId(coverId)),
      );
      return;
    }

    // Fallback for tests that mock AuthRepository without `servers`.
    final isAuth = _tryIsAuthenticated();
    if (_wasAuthenticated && !isAuth) {
      _wasAuthenticated = false;
      Log.trace("user logged out, clearing remote server covers");
      await _clearCoversMatching(_isRemoteCoverId);
      return;
    }
    _wasAuthenticated = isAuth;
  }

  String? _serverIdForCoverUri(Uri uri) {
    final servers = _tryAuthServers();
    if (servers == null || servers.isEmpty) return null;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    int stripCount = 0;
    if (segments.length >= 2 &&
        segments[segments.length - 2] == "rest" &&
        segments.last == "getCoverArt") {
      stripCount = 2;
    } else if (segments.isNotEmpty && segments.last == "getCoverArt") {
      stripCount = 1;
    }
    final uriBase = segments.sublist(0, segments.length - stripCount);
    final uriScheme = uri.scheme.toLowerCase();
    final uriHost = uri.host.toLowerCase();

    for (final server in servers) {
      final sUri = server.uri;
      if (sUri.scheme.toLowerCase() != uriScheme) continue;
      if (sUri.host.toLowerCase() != uriHost) continue;
      if (sUri.port != uri.port) continue;
      final serverBase = sUri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (listEquals(uriBase, serverBase)) {
        return server.id;
      }
    }
    return null;
  }

  @visibleForTesting
  String urlToKey(String url) => _urlToKey(url);

  String _urlToKey(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.pathSegments.isEmpty ||
        uri.pathSegments.last != "getCoverArt") {
      return url;
    }
    final String? rawId = uri.queryParameters["id"];
    final String size = uri.queryParameters["size"] ?? "512";
    if (rawId == null) return url;
    final serverId = _serverIdForCoverUri(uri);
    final id = serverId != null && scopeServerId(rawId) != serverId
        ? scopeId(serverId, rawId)
        : rawId;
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
    if (kIsWeb || persistBytesInRow) {
      final dir = fs.directory(_cacheDirPath ??= "/covers");
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    }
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
    if (persistBytesInRow) return obj.bytes != null && obj.bytes!.isNotEmpty;
    return cacheFileExists(obj.coverId, obj.size);
  }

  Future<bool> cacheFileExists(String coverId, int size) async {
    if (persistBytesInRow) {
      final entry = await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .getSingleOrNull();
      final exists =
          entry != null && entry.bytes != null && entry.bytes!.isNotEmpty;
      if (!exists) {
        _memCache.remove(getKey(coverId, size));
        await _db.managers.coverCacheTable
            .filter((f) => f.coverId(coverId) & f.size(size))
            .delete();
      }
      return exists;
    }
    File f = await cacheFile(coverId, size);
    final exists = await _fileReadable(f);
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