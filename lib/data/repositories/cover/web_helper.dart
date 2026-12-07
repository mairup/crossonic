/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:math';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/cover/not_found_response.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart';
import 'package:rxdart/rxdart.dart';

const _httpWeekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _httpMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Formats [date] as an RFC 1123 HTTP date (e.g. `Thu, 03 Dec 2026 18:56:13 GMT`),
/// without relying on `dart:io`'s `HttpDate` (unsupported on web).
@visibleForTesting
String formatHttpDate(DateTime date) {
  final utc = date.toUtc();
  String two(int n) => n < 10 ? '0$n' : '$n';
  final year = utc.year.toString().padLeft(4, '0');
  return '${_httpWeekdays[utc.weekday - 1]}, '
      '${two(utc.day)} ${_httpMonths[utc.month - 1]} $year '
      '${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)} GMT';
}

class WebHelper {
  static const int concurrentFetches = 10;
  static const statusCodesNewFile = [200, 202];
  static const statusCodesFileNotChanged = [304];

  final CoverRepository _coverRepo;
  final Database _db;
  final SubsonicRepository _subsonic;
  final Map<String, BehaviorSubject<FileResponse>> _memCache;
  final Queue<(String, int)> _queue = Queue();
  final http.Client _http = http.Client();

  /// Cover bytes for ids owned by the local library, used before any network
  /// request. Null when no local library is wired in.
  final LocalCoverProvider? localProvider;

  WebHelper({
    required this._coverRepo,
    required this._db,
    required this._subsonic,
    this.localProvider,
  }) : _memCache = {};

  ///Download the file from the url
  Stream<FileResponse> downloadFile(
    String coverId,
    int size, {
    bool ignoreMemCache = false,
  }) {
    final key = CoverRepository.getKey(coverId, size);
    var subject = _memCache[key];
    if (subject == null || ignoreMemCache) {
      subject = BehaviorSubject<FileResponse>();
      _memCache[key] = subject;
      _downloadOrAddToQueue(coverId, size);
    }
    return subject.stream;
  }

  var concurrentCalls = 0;

  Future<void> _downloadOrAddToQueue(String coverId, int size) async {
    final key = CoverRepository.getKey(coverId, size);
    //Add to queue if there are too many calls.
    if (concurrentCalls >= concurrentFetches) {
      _queue.add((coverId, size));
      return;
    }
    Log.trace("CacheManager: Downloading cover for $coverId size $size");

    concurrentCalls++;
    final subject = _memCache[key]!;
    try {
      await for (final result in _updateFile(coverId, size)) {
        subject.add(result);
      }
    } on Object catch (e, stackTrace) {
      subject.addError(e, stackTrace);
    } finally {
      concurrentCalls--;
      await subject.close();
      _memCache.remove(key);
      _checkQueue();
    }
  }

  void _checkQueue() {
    if (_queue.isEmpty) return;
    final next = _queue.removeFirst();
    _downloadOrAddToQueue(next.$1, next.$2);
  }

  ///Download the file from the url
  Stream<FileResponse> _updateFile(String coverId, int size) async* {
    DateTime? lastDownload;
    if (await _coverRepo.cacheFileExists(coverId, size)) {
      final cacheObj = await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .getSingleOrNull();
      lastDownload = cacheObj?.downloadTime;
    }

    // A cover owned by the local library never has an HTTP server to request
    // it from: try downscaling a larger cached copy (scoped or unscoped), then
    // fall back to localProvider / local DB lookup, and fail cleanly if absent.
    // Unscoped ids belong to the local library too — playlist covers and song
    // rows carry the raw id — and resolve locally instead of round-tripping a
    // server that cannot know them.
    final coverServerId = scopeServerId(coverId);
    if (coverServerId == AuthRepository.localServerId ||
        coverServerId == null) {
      final rawId = scopeRawId(coverId);
      final lookupIds = rawId == coverId ? [coverId] : [coverId, rawId];
      final largerCacheObj = await _db.managers.coverCacheTable
          .filter((f) => f.coverId.isIn(lookupIds) & f.size.isBiggerThan(size))
          .orderBy((o) => o.size.asc())
          .limit(1)
          .getSingleOrNull();
      if (largerCacheObj != null) {
        final response = await _resizeExistingCover(
          largerCacheObj.coverId,
          largerCacheObj.size,
          largerCacheObj.validTill,
          size,
          targetCoverId: coverId,
        );
        if (response != null) {
          yield response;
          return;
        }
      }
      final bytes =
          await localProvider?.call(coverId, size) ??
          await _coverRepo.readCoverBytes(coverId, size);
      if (bytes != null) {
        await _coverRepo.putCover(coverId, bytes, size: size, evict: false);
        yield FileInfo(
          await _coverRepo.cacheFile(coverId, size),
          FileSource.Cache,
          DateTime.now().add(const Duration(days: 3650)),
          CoverRepository.getKey(coverId, size),
        );
        return;
      }
      if (coverServerId == AuthRepository.localServerId) {
        throw StateError("Local cover not found: $coverId");
      }
      // unscoped and not owned by the local library: a legacy raw remote id —
      // the server path below answers for it
    }

    final uri = _subsonic.getCoverUri(coverId, size: size);
    try {
      final response = await _download(uri, lastDownload: lastDownload);
      yield* _manageResponse(coverId, size, uri, response);
    } catch (e) {
      final largerCacheObj = await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size.isBiggerThan(size))
          .orderBy((o) => o.size.asc())
          .limit(1)
          .getSingleOrNull();
      if (largerCacheObj != null) {
        final response = await _resizeExistingCover(
          largerCacheObj.coverId,
          largerCacheObj.size,
          largerCacheObj.validTill,
          size,
        );
        if (response != null) {
          yield response;
          return;
        }
      }
      rethrow;
    }
  }

  static Uint8List? _resizeImageBytes(Uint8List fileContent, int targetSize) {
    final Decoder? decoder = findDecoderForData(fileContent);
    if (decoder == null) {
      return null;
    }
    final Image? image = decoder.decode(fileContent);
    if (image == null) {
      return null;
    }
    final Image newImage;
    if (image.width > image.height) {
      newImage = resize(
        image,
        height: targetSize,
        width: max(1, (targetSize * (image.width / image.height)).round()),
      );
    } else {
      newImage = resize(
        image,
        width: targetSize,
        height: max(1, (targetSize * (image.height / image.width)).round()),
      );
    }
    return encodeJpg(newImage, quality: 85);
  }

  // Static so the Isolate.run closure captures only (bytes, targetSize) and
  // never closes over the WebHelper instance.
  static Future<Uint8List?> _resizeBytes(Uint8List bytes, int targetSize) {
    if (kIsWeb) {
      return SynchronousFuture(_resizeImageBytes(bytes, targetSize));
    }
    return Isolate.run<Uint8List?>(() => _resizeImageBytes(bytes, targetSize));
  }

  Future<FileResponse?> _resizeExistingCover(
    String coverId,
    int size,
    DateTime validTill,
    int targetSize, {
    String? targetCoverId,
  }) async {
    if (!await _coverRepo.cacheFileExists(coverId, size)) {
      return null;
    }
    final file = await _coverRepo.cacheFile(coverId, size);
    Uint8List? fileContent;
    if (await file.exists()) {
      try {
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) fileContent = bytes;
      } on Object {
        fileContent = null;
      }
    }
    if (fileContent == null && _coverRepo.persistBytesInRow) {
      final entry = await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .getSingleOrNull();
      final rowBytes = entry?.bytes;
      if (rowBytes != null && rowBytes.isNotEmpty) {
        fileContent = rowBytes;
      }
    }
    if (fileContent == null) return null;

    final newImage = await _resizeBytes(fileContent, targetSize);
    if (newImage == null) {
      Log.warn(
        "Failed to decode or downsize existing cover image: ${file.path}",
      );
      return null;
    }

    final destCoverId = targetCoverId ?? coverId;
    var newFile = await _coverRepo.cacheFile(destCoverId, targetSize);
    await newFile.parent.create(recursive: true);
    newFile = await newFile.writeAsBytes(newImage);

    await _db.managers.coverCacheTable.create(
      (o) => o(
        coverId: destCoverId,
        size: targetSize,
        downloadTime: DateTime.now(),
        fileFullyWritten: true,
        validTill: validTill,
        fileSizeKB: ((newImage.length) / 1000).floor(),
        bytes: _coverRepo.persistBytesInRow
            ? Value(newImage)
            : const Value.absent(),
      ),
      onConflict: DoUpdate(
        (old) => CoverCacheTableCompanion(
          downloadTime: Value(DateTime.now()),
          fileFullyWritten: const Value(true),
          validTill: Value(validTill),
          fileSizeKB: Value(((newImage.length) / 1000).floor()),
          bytes: _coverRepo.persistBytesInRow
              ? Value(newImage)
              : const Value.absent(),
        ),
      ),
    );

    return FileInfo(
      newFile,
      FileSource.Cache,
      validTill,
      CoverRepository.getKey(destCoverId, targetSize),
    );
  }

  Future<FileServiceResponse> _download(
    Uri uri, {
    DateTime? lastDownload,
  }) async {
    final headers = <String, String>{};

    if (lastDownload != null) {
      headers['if-modified-since'] = formatHttpDate(lastDownload);
    }

    final req = http.Request("GET", uri);
    req.headers.addAll(headers);
    final httpResponse = await _http
        .send(req)
        .timeout(const Duration(seconds: 10));
    if (statusCodesNewFile.contains(httpResponse.statusCode)) {
      if (httpResponse.headers["content-type"]?.startsWith("application/") ??
          false) {
        await httpResponse.stream.drain();
        return NotFoundResponse();
      }
    }
    return HttpGetResponse(httpResponse);
  }

  Stream<FileResponse> _manageResponse(
    String coverId,
    int size,
    Uri uri,
    FileServiceResponse response,
  ) async* {
    final hasNewFile = statusCodesNewFile.contains(response.statusCode);
    final keepOldFile = statusCodesFileNotChanged.contains(response.statusCode);
    if (!hasNewFile && !keepOldFile) {
      await response.content.drain();
      throw HttpExceptionWithStatus(
        response.statusCode,
        'Invalid statusCode: ${response.statusCode}',
        uri: uri,
      );
    }

    if (hasNewFile) {
      await for (final progress in _saveFile(coverId, size, response)) {
        yield DownloadProgress(
          CoverRepository.getKey(coverId, size),
          response.contentLength,
          progress,
        );
      }
    } else if (keepOldFile) {
      await response.content.drain();
      await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .update(
            (o) => o(
              validTill: Value(response.validTill),
              downloadTime: Value(DateTime.now()),
            ),
          );
    }

    yield FileInfo(
      await _coverRepo.cacheFile(coverId, size),
      FileSource.Online,
      response.validTill,
      CoverRepository.getKey(coverId, size),
      statusCode: response.statusCode,
    );
  }

  Stream<int> _saveFile(
    String coverId,
    int size,
    FileServiceResponse response,
  ) {
    final receivedBytesResultController = StreamController<int>();
    _saveFileAndPostUpdates(
      coverId,
      size,
      receivedBytesResultController,
      response,
    );
    return receivedBytesResultController.stream;
  }

  Future<void> _saveFileAndPostUpdates(
    String coverId,
    int size,
    StreamController<int> receivedBytesResultController,
    FileServiceResponse response,
  ) async {
    final file = await _coverRepo.cacheFile(coverId, size);
    await file.create(recursive: true);

    await _db.managers.coverCacheTable.create(
      (o) => o(
        coverId: coverId,
        size: size,
        downloadTime: DateTime.now(),
        fileFullyWritten: false,
        validTill: response.validTill,
        fileSizeKB: ((response.contentLength ?? 0) / 1000).floor(),
      ),
      onConflict: DoUpdate(
        (old) => CoverCacheTableCompanion(
          downloadTime: Value(DateTime.now()),
          fileFullyWritten: const Value(false),
          validTill: Value(response.validTill),
          fileSizeKB: Value(((response.contentLength ?? 0) / 1000).floor()),
        ),
      ),
    );

    bool success = false;
    var receivedBytes = 0;
    // only web keeps the bytes in the row; do not hold the image twice on native
    final collected = _coverRepo.persistBytesInRow ? <int>[] : null;
    try {
      final sink = file.openWrite();
      await response.content
          .map((s) {
            receivedBytes += s.length;
            collected?.addAll(s);
            receivedBytesResultController.add(receivedBytes);
            return s;
          })
          .pipe(sink);
      success = true;
    } on Object catch (e, stacktrace) {
      receivedBytesResultController.addError(e, stacktrace);
      await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .delete();
    }
    await receivedBytesResultController.close();
    if (success) {
      await _db.managers.coverCacheTable
          .filter((f) => f.coverId(coverId) & f.size(size))
          .update(
            (o) => o(
              fileFullyWritten: const Value(true),
              fileSizeKB: Value((receivedBytes / 1000).floor()),
              // web has no cache directory across reloads: the row is the cache
              bytes: collected != null
                  ? Value(Uint8List.fromList(collected))
                  : const Value.absent(),
            ),
          );
    }
  }
}
