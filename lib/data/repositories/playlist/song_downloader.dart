/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/playlist/downloader_storage.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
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
/// [total] is the number of songs in the offline library, [downloaded] the
/// files already on disk, [queued] and [downloading] the transfers waiting
/// and in flight. A browser has no offline library, so it reports an empty
/// progress and [SongDownloader.localSyncSupported] is false there.
class SyncProgress {
  const SyncProgress({
    this.total = 0,
    this.downloaded = 0,
    this.queued = 0,
    this.downloading = 0,
  });

  final int total;
  final int downloaded;
  final int queued;
  final int downloading;

  /// Songs that are in the library but not on disk yet. Clamped: the status
  /// map can briefly hold entries for songs that just left the library, and
  /// the next [SongDownloader.update] deletes their files.
  int get remaining => total > downloaded ? total - downloaded : 0;

  /// True while any song is queued or transferring.
  bool get active => queued > 0 || downloading > 0;
}

class SongDownloader extends ChangeNotifier implements LocalSongSource {
  static const _taskGroup = "song_download";

  /// Key the "keep every favorite song offline" setting is stored under.
  static const favoritesDownloadKey = "favorites.download";

  final db.Database _db;
  final AuthRepository _auth;
  final SubsonicService _subsonic;
  final SubsonicRepository _subsonicRepo;
  final KeyValueStore _keyValue;
  final FavoritesRepository _favorites;

  /// The HTTP client and the platform save dialog are injectable so the
  /// transfer between them can be tested without a network or a dialog.
  final http.Client _client;
  final SaveBytesToDisk _saveBytes;

  /// The enqueue call is injectable so the cleanup after a failed enqueue can
  /// be tested without a real FileDownloader.
  final Future<bool> Function(DownloadTask) _enqueue;

  final Map<String, DownloadStatus> _downloadStatus = {};

  SongDownloader({
    required this._db,
    required this._auth,
    required this._subsonic,
    required this._subsonicRepo,
    required this._keyValue,
    required this._favorites,
    http.Client? client,
    SaveBytesToDisk? saveBytes,
    Future<bool> Function(DownloadTask)? enqueue,
  }) : _client = client ?? http.Client(),
       _saveBytes = saveBytes ?? saveBytesToDisk,
       _enqueue = enqueue ?? ((task) => FileDownloader().enqueue(task)) {
    // a song starred while favorites download is enabled belongs in the
    // offline library too, and no page has to be open for that to happen
    _favorites.addListener(_onFavoritesChanged);
  }

  String? _dir;

  Future<void> init() async {
    if (kIsWeb) return;
    Log.debug("initializing song downloader...");
    _downloadFavorites =
        await _keyValue.loadBool(favoritesDownloadKey) ?? false;
    final applicationSupport = await getApplicationSupportDirectory();
    _dir = path.join(applicationSupport.path, "downloaded_songs");
    final dir = await Directory(_dir!).create(recursive: true);

    if (Platform.isAndroid) {
      applicationSupport.list().forEach((file) {
        if (path
            .basename(file.path)
            .startsWith("com.bbflight.background_downloader")) {
          file.delete();
        }
      });
    }

    await FileDownloader().trackTasksInGroup(_taskGroup);
    FileDownloader().registerCallbacks(
      group: _taskGroup,
      taskStatusCallback: _statusCallback,
    );
    _downloadStatus.addEntries(
      await dir
          .list()
          .map(
            (f) => MapEntry(path.basename(f.path), DownloadStatus.downloaded),
          )
          .toList(),
    );
    _downloadStatus.addEntries(
      (await _db.managers.downloadTask
              .filter(
                (f) =>
                    f.group(_taskGroup) &
                    f.type(DownloaderStorage.typeRecord) &
                    f.status.isIn([
                      TaskStatus.enqueued.name,
                      TaskStatus.running.name,
                    ]),
              )
              .get())
          .map(
            (t) => MapEntry(
              t.taskId,
              t.status == TaskStatus.running.name
                  ? DownloadStatus.downloading
                  : DownloadStatus.enqueued,
            ),
          ),
    );
    notifyListeners();
  }

  @override
  bool isDownloaded(String songId) =>
      _downloadStatus[songId] == DownloadStatus.downloaded;

  bool isDownloading(String songId) =>
      _downloadStatus[songId] == DownloadStatus.downloading;

  bool isEnqueued(String songId) =>
      _downloadStatus[songId] == DownloadStatus.enqueued;

  DownloadStatus getStatus(String songId) =>
      _downloadStatus[songId] ?? DownloadStatus.none;

  /// Local sync exists only on native: the browser has no offline library, it
  /// hands single files to the platform. Every surface that shows local sync
  /// state gates on this flag, so the browser renders none of it.
  bool get localSyncSupported => !kIsWeb;

  @override
  String? getPath(String songId) {
    if (kIsWeb || _dir == null) return null;
    final p = path.join(_dir!, songId);
    if (isDownloaded(songId)) return p;
    return null;
  }

  Timer? _updateDebounce;

  void update([bool disableTimeout = false]) {
    if (kIsWeb) return;
    _updateDebounce?.cancel();
    if (disableTimeout) {
      _update();
      return;
    }
    _updateDebounce = Timer(const Duration(seconds: 5), _update);
  }

  bool _updating = false;

  Future<void> _update() async {
    if (kIsWeb || _updating || _dir == null) return;
    _updating = true;
    Log.debug("updating download status of songs in the offline library");
    final songIds = await offlineSongIds();

    final records = await FileDownloader().database.allRecords(
      group: _taskGroup,
    );
    Log.trace("canceling downloads that are no longer needed");
    await FileDownloader().cancelAll(
      tasks: records
          .where((r) => !songIds.contains(r.taskId))
          .map((r) => r.task),
    );

    final dir = await Directory(_dir!).create(recursive: true);

    await dir.list().forEach((f) {
      final id = path.basename(f.path);
      if (songIds.contains(id)) {
        songIds.remove(id);
        _downloadStatus[id] = DownloadStatus.downloaded;
        Log.trace("found downloaded file for song $id");
      } else {
        File(f.path).delete();
        FileDownloader().database.deleteRecordWithId(id);
        _downloadStatus.remove(id);
        Log.debug("deleted downloaded file for song $id");
      }
    });

    for (final id in songIds.toList()) {
      final record = await FileDownloader().database.recordForId(id);
      if (record != null) {
        if (record.status.isFinalState) {
          await FileDownloader().database.deleteRecordWithId(id);
          _downloadStatus.remove(id);
        } else {
          songIds.remove(id);
        }
      }
    }

    if (songIds.isNotEmpty) {
      Log.debug(
        "found ${songIds.length} songs that still need to be downloaded, enqueuing...",
      );
    }

    final tasks = <DownloadTask>[];
    final taskIds = <String>[];
    for (final id in songIds) {
      final uri = await downloadUriFor(id);
      // a song whose metadata can't be resolved this round is skipped;
      // the next update() retries it
      if (uri == null) {
        continue;
      }
      tasks.add(
        DownloadTask(
          group: _taskGroup,
          url: uri.toString(),
          httpRequestMethod: "GET",
          allowPause: true,
          baseDirectory: BaseDirectory.applicationSupport,
          directory: "downloaded_songs",
          filename: id,
          requiresWiFi: true,
          taskId: id,
          updates: Updates.status,
          retries: 5,
        ),
      );
      taskIds.add(id);
    }

    final result = await FileDownloader().enqueueAll(tasks);
    _downloadStatus.addEntries(
      // taskIds is built alongside tasks, so the enqueue result indexes line
      // up with the ids; indexing songIds would shift after a skipped song.
      taskIds.indexed
          .where((i) => result[i.$1] && !_downloadStatus.containsKey(i.$2))
          .map((i) => MapEntry(i.$2, DownloadStatus.enqueued)),
    );
    _updating = false;
  }

  bool _downloadFavorites = false;

  /// Whether every favorite song is kept in the offline library.
  bool get downloadFavorites => _downloadFavorites;

  void _onFavoritesChanged() {
    if (_downloadFavorites) update();
  }

  /// Turns "keep every favorite song offline" on or off. Enabling fetches the
  /// current favorites first: the offline library can only hold songs whose
  /// metadata the server has confirmed, and a freshly installed client has
  /// none of them synced yet. Disabling keeps the files of songs that are
  /// still part of a downloaded playlist or were downloaded individually.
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
    update(true);
    return const Result.ok(null);
  }

  /// The ids of every song that belongs in the offline library: the tracks of
  /// downloaded playlists, songs downloaded individually and, while favorites
  /// download is enabled, every favorite song. [update] enqueues whatever is
  /// missing from this set and deletes the files of whatever left it, so this
  /// is the single place a new kind of offline song has to be added.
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

    // songs requested individually from the song context menu
    songIds.addAll(
      (await _db.managers.songDownloadTable.get())
          .map((r) => r.songId)
          .toSet(),
    );

    if (!_downloadFavorites) return songIds;

    songIds.addAll(
      (await (_db.selectOnly(_db.favoritesTable)
                ..addColumns([_db.favoritesTable.id])
                ..where(_db.favoritesTable.type.equals(FavoriteType.song.name)))
              .map((row) => row.read(_db.favoritesTable.id))
              .get())
          .nonNulls,
    );
    return songIds;
  }

  /// Snapshot of the background sync for the settings status display: the size
  /// of the offline library, the files already on disk, and the transfers
  /// queued or in flight. The per-item counts come from the same map the row
  /// indicators read, the total from [offlineSongIds], so the snapshot always
  /// agrees with what [update] would enqueue. A browser has no offline
  /// library, so it reports an empty progress.
  Future<SyncProgress> syncProgress() async {
    if (kIsWeb) return const SyncProgress();
    final total = (await offlineSongIds()).length;
    var downloaded = 0;
    var queued = 0;
    var downloading = 0;
    for (final status in _downloadStatus.values) {
      switch (status) {
        case DownloadStatus.downloaded:
          downloaded++;
        case DownloadStatus.enqueued:
          queued++;
        case DownloadStatus.downloading:
          downloading++;
        case DownloadStatus.none:
          break;
      }
    }
    return SyncProgress(
      total: total,
      downloaded: downloaded,
      queued: queued,
      downloading: downloading,
    );
  }

  void _statusCallback(TaskStatusUpdate status) {
    final previousStatus = _downloadStatus[status.task.taskId];
    switch (status.status) {
      case TaskStatus.enqueued:
        _downloadStatus[status.task.taskId] = DownloadStatus.enqueued;
      case TaskStatus.running:
        _downloadStatus[status.task.taskId] = DownloadStatus.downloading;
      case TaskStatus.complete:
        _downloadStatus[status.task.taskId] = DownloadStatus.downloaded;
      case TaskStatus.notFound || TaskStatus.failed || TaskStatus.canceled:
        // a failed transcode must not leave a partial file behind;
        // download files are keyed by taskId
        _deletePartialFile(status.task.taskId);
        _downloadStatus.remove(status.task.taskId);
      case TaskStatus.waitingToRetry || TaskStatus.paused:
        _downloadStatus[status.task.taskId] = DownloadStatus.enqueued;
    }
    if (previousStatus != _downloadStatus[status.task.taskId]) {
      notifyListeners();
    }
  }

  void _deletePartialFile(String taskId) {
    if (_dir == null) return;
    final file = File(path.join(_dir!, taskId));
    if (file.existsSync()) {
      Log.trace("deleting partial download for song $taskId");
      unawaited(file.delete());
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
      final file = File(path.join(_dir!, song.id));
      if (file.existsSync()) {
        await file.delete();
      }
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
    final enqueued = await _enqueue(
      DownloadTask(
        group: _taskGroup,
        url: uri.toString(),
        httpRequestMethod: "GET",
        allowPause: true,
        baseDirectory: BaseDirectory.applicationSupport,
        directory: "downloaded_songs",
        filename: song.id,
        requiresWiFi: true,
        taskId: song.id,
        updates: Updates.status,
        retries: 5,
      ),
    );
    if (!enqueued) {
      // The row is inserted before the enqueue; a row with no task would make
      // _update() re-enqueue this song forever, showing a phantom download state.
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
    Log.debug("clearing song downloads");
    // the setting is wiped with the rest of the database on logout, so the
    // in-memory copy must not outlive the songs it kept offline
    _downloadFavorites = false;
    Log.trace("canceling download tasks");
    await FileDownloader().cancelAll(group: _taskGroup);
    await FileDownloader().database.deleteAllRecords(group: _taskGroup);
    if (_dir == null) return;
    try {
      Log.trace("deleting song download directory");
      await Directory(_dir!).delete(recursive: true);
    } catch (_) {}
    Log.trace("clearing download status");
    _downloadStatus.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _favorites.removeListener(_onFavoritesChanged);
    super.dispose();
  }

  /// Builds the download URL for a song. An mp3 source is fetched as the
  /// original file; every other source is transcoded server-side to mp3 at
  /// 320 kbps (the highest the server produces on the fly), so a saved file is
  /// never a format a player cannot open. When [choice] is given the URL is
  /// built straight from its mode and params, with no metadata round-trip.
  /// Returns null when the song metadata can't be resolved from the server.
  Future<Uri?> downloadUriFor(String id, {DownloadChoice? choice}) async {
    if (choice != null) {
      return _downloadUri(id, choice.mode, choice.params);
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

  /// Builds the transfer URL for [id] in [mode] with [params], signed for the
  /// current connection.
  Uri _downloadUri(String id, DownloadMode mode, Map<String, String> params) {
    final query = _subsonic.generateQuery({
      "id": [id],
      ...params.map((k, v) => MapEntry(k, [v])),
    }, _auth.con.auth);
    return Uri.parse(
      '${_auth.con.baseUri}/rest/${mode == DownloadMode.stream ? "stream" : "download"}${Uri(queryParameters: query)}',
    );
  }

  /// Saves the song to the machine as a single file, for platforms with no
  /// offline library. Keeps the previous single-click behaviour by saving the
  /// default choice. Nothing is recorded, so the same song can be saved as
  /// often as the user asks.
  Future<Result<void>> saveToDisk(Song song) async {
    // saveWithChoice resolves the URL and reports the same metadata failure,
    // so no pre-resolution is needed here
    final result = await saveWithChoice(song, defaultDownloadChoice(song));
    return switch (result) {
      Ok() => const Result.ok(null),
      Err(:final error) => Result.error(error),
    };
  }

  /// Saves the song to the machine as a single named file on native
  /// platforms (kept for existing callers): saves the default choice.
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

  /// Saves [song] in [choice]'s format: streams the bytes with progress and an
  /// abort hook, then hands them to the platform (a Blob download named by us
  /// on web, the temp file + save dialog on native). Returns the saved path
  /// ('' on web), [CanceledException] when [cancellation] fired, and the real
  /// error otherwise. No row is recorded and the offline library is untouched.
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
    if (kIsWeb) {
      final result = await saveUrlToDisk(
        url: uri.toString(),
        filename: filename,
        mimeType: mimeType,
        onProgress: onProgress,
        cancellation: cancellation,
      );
      return switch (result) {
        Ok() => const Result.ok(""),
        Err(:final error) => Result.error(error),
      };
    }
    // the temp dir is asked for inside the transfer so a platform without a
    // temporary directory fails like any other transfer error
    String? tempPath;
    IOSink? sink;
    try {
      final tempDir = await getTemporaryDirectory();
      tempPath = path.join(
        tempDir.path,
        "crossonic-save-${song.id}-${DateTime.now().microsecondsSinceEpoch}",
      );
      final response = await _client.send(http.Request("GET", uri));
      if (response.statusCode != 200) {
        return Result.error(ServerException(response.statusCode));
      }
      // stream to disk so a full album-side transfer never buffers in memory
      final total = response.contentLength ?? choice.sizeBytes;
      final tempFile = File(tempPath);
      sink = tempFile.openWrite();
      var received = 0;
      onProgress?.call(0, total);
      await for (final chunk in response.stream) {
        if (cancellation?.isCanceled ?? false) {
          // the finally closes the sink and deletes the temp file
          return const Result.error(CanceledException());
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.close();
      sink = null;
      final bytes = await tempFile.readAsBytes();
      return await _saveBytes(
        filename: filename,
        mimeType: mimeType,
        bytes: bytes,
      );
    } catch (e) {
      if (cancellation?.isCanceled ?? false) {
        return const Result.error(CanceledException());
      }
      return Result.error(AppException("Download failed: $e"));
    } finally {
      // a stream error exits through the catch with the sink still open; on
      // Windows the delete below would then fail and leak the temp file
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      // the temp file is ours alone: the save dialog, a cancel and an
      // error all leave it behind, and it must not outlive the operation
      final temp = tempPath;
      if (temp != null) {
        try {
          await File(temp).delete();
        } catch (_) {}
      }
    }
  }
}
