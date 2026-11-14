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
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/playlist/downloader_storage.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/save_file.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

enum DownloadStatus { none, enqueued, downloading, downloaded }

class SongDownloader extends ChangeNotifier implements LocalSongSource {
  static const _taskGroup = "song_download";

  final db.Database _db;
  final AuthRepository _auth;
  final SubsonicService _subsonic;
  final SubsonicRepository _subsonicRepo;

  final Map<String, DownloadStatus> _downloadStatus = {};

  SongDownloader({
    required this._db,
    required this._auth,
    required this._subsonic,
    required this._subsonicRepo,
  });

  String? _dir;

  Future<void> init() async {
    if (kIsWeb) return;
    Log.debug("initializing song downloader...");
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
    Log.debug("updating download status of songs in downloaded playlists");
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
    }

    final result = await FileDownloader().enqueueAll(tasks);
    _downloadStatus.addEntries(
      songIds.indexed
          .where((i) => result[i.$1] && !_downloadStatus.containsKey(i.$2))
          .map((i) => MapEntry(i.$2, DownloadStatus.enqueued)),
    );
    _updating = false;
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
    final enqueued = await FileDownloader().enqueue(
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
      return const Result.error(AppException("Failed to schedule download"));
    }
    _downloadStatus[song.id] = DownloadStatus.enqueued;
    notifyListeners();
    return const Result.ok(null);
  }

  Future<void> clear() async {
    if (kIsWeb) return;
    Log.debug("clearing song downloads");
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

  /// Builds the download URL for a song. FLAC sources are transcoded
  /// server-side to mp3 at 320 kbps (the highest the server produces on the
  /// fly); every other source is fetched as the original file so nothing is
  /// re-encoded needlessly. Returns null when the song metadata can't be
  /// resolved from the server.
  Future<Uri?> downloadUriFor(String id) async {
    final result = await _subsonicRepo.getSong(id);
    switch (result) {
      case Err():
        Log.debug("can't resolve metadata for song $id");
        return null;
      case Ok():
    }
    final song = result.value;
    final fmt = determineDownloadMode(song.contentType, song.bitRate);
    final query = _subsonic.generateQuery(
      {
        "id": [id],
        ...fmt.params.map((k, v) => MapEntry(k, [v])),
      },
      _auth.con.auth,
    );
    return Uri.parse(
      '${_auth.con.baseUri}/rest/${fmt.mode == DownloadMode.stream ? 'stream' : 'download'}${Uri(queryParameters: query)}',
    );
  }

  /// Saves the song to the machine as a single file, for platforms with no
  /// offline library: the web client hands the URL to the browser, whose own
  /// download UI is the progress. Nothing is recorded, so the same song can be
  /// saved as often as the user asks.
  Future<Result<void>> saveToDisk(Song song) async {
    final uri = await downloadUriFor(song.id);
    if (uri == null) {
      return Result.error(
        AppException("Can't download '${song.title}': metadata unavailable"),
      );
    }
    // the extension follows the same rule the URL builder applies, so the name
    // matches what the server actually serves
    final mode = determineDownloadMode(song.contentType, song.bitRate).mode;
    if (!saveFile(uri.toString(), downloadFilename(song, mode))) {
      return const Result.error(
        AppException("Saving files is not supported on this platform"),
      );
    }
    return const Result.ok(null);
  }
}
