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
import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/local_library/folder_source_platform.dart';
import 'package:crossonic/data/repositories/local_library/sync_folder_target.dart';
import 'package:crossonic/data/repositories/local_library/sync_library_writer.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_failure_cooldown.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/playlist/downloader_storage.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/playlist/sync_layout.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/exceptions.dart';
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
/// and in flight, [paused] the queued transfers that cannot run right now
/// (the wifi requirement), [failed] the songs whose last transfer the server
/// refused and which are in the retry cooldown, and [target] the song
/// currently transferring, named from the metadata the sync cached. A browser
/// has no offline library, so it reports an empty progress and
/// [SongDownloader.localSyncSupported] is false there.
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

  /// The song in flight, for the display to name. Null when nothing is
  /// transferring, or when the song's metadata row is not cached.
  final ({String title, String artist})? target;

  /// Songs that are in the library but not on disk yet. The counts are taken
  /// over the library only, so this is never negative.
  int get remaining => total - downloaded;
}

/// The format songs in the offline library are stored in. [best] keeps the
/// highest quality the server has (the original file). [compressed] stores the
/// server's mp3 transcode: an mp3 source keeps its own bytes, every other
/// source is transcoded to mp3 at the 320 kbps ceiling the server clamps to.
/// This is the policy behind the "Best available quality" / "Compressed MP3"
/// toggle in the sync settings.
enum SyncQuality { best, compressed }

/// The collection kind a sync request names. A synced collection's songs join
/// the offline library through their cached `song` rows.
enum SyncCollectionType { album, artist }

class SongDownloader extends ChangeNotifier implements LocalSongSource {
  static const _taskGroup = "song_download";

  /// Key the "keep every favorite song offline" setting is stored under.
  static const favoritesDownloadKey = "favorites.download";

  /// Key the offline-library storage quality is stored under. [init] reads it
  /// back and [setSyncQuality] writes it, so the choice survives a restart.
  /// Nothing else may write it: a direct write skips the re-fetch of the files
  /// the old setting asked for.
  static const syncQualityKey = "sync.quality";

  /// Key the folder the sync stores its files in is stored under. An absent
  /// key means the app's own folder, which is where every client kept the
  /// library before the setting existed; [init] reads it back, and only
  /// [setSyncFolder] writes it, because a direct write skips the move of the
  /// files already synced.
  static const syncFolderKey = "sync.download.dir";

  /// Key the server config id the sync folder caches is stored under. The
  /// synced library is a cache of ONE server: every synced file is that
  /// server's item made local. An absent key means no server was picked yet;
  /// [init] reads it back and infers it from the folder's provenance binding
  /// when absent, and only [setSyncServer] writes it, because the change
  /// carries the keep-as-custom / clear-and-re-sync decision for the existing
  /// cache.
  static const syncServerKey = "sync.serverId";

  /// The default quality: the format the sync flow has always stored, so
  /// existing clients and their downloaded files keep behaving the same.
  static const defaultSyncQuality = SyncQuality.compressed;

  /// Resolves the stored quality setting. An absent key means the default; a
  /// value this build does not know (one a newer version wrote, or a corrupted
  /// store) falls back to the default too, so an unknown policy neither breaks
  /// startup nor stores songs in a format nobody picked.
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

  /// The HTTP client and the platform save dialog are injectable so the
  /// transfer between them can be tested without a network or a dialog.
  final http.Client _client;
  final SaveBytesToDisk _saveBytes;

  /// The enqueue call is injectable so the cleanup after a failed enqueue can
  /// be tested without a real FileDownloader.
  final Future<bool> Function(DownloadTask) _enqueue;

  /// The local format lookup is injectable so the sync's format decision can
  /// be tested without a database. The default reads the metadata the sync
  /// already cached in the `song` table.
  final Future<({DownloadMode mode, Map<String, String> params})?> Function(
    String songId,
  )
  _localFormat;

  /// The app's own folder for the offline library. Injectable so the folder
  /// setting can be tested without path_provider.
  late final Future<String> Function() _defaultDir;

  /// The only tree an Android app can write to without a storage permission.
  /// Null on every other platform, where any folder on the filesystem is
  /// allowed. Injectable for the same reason as [_defaultDir].
  late final Future<String?> Function() _androidBase;

  /// Cancels the transfers in flight. Injectable so changing the folder can be
  /// tested without the download plugin.
  late final Future<void> Function() _cancelGroup;

  /// Runs the sync pass right away. Injectable so a settings change can be
  /// tested without the download plugin.
  late final void Function() _syncPass;

  /// Bridge for Android Storage Access Framework operations. Injectable for
  /// tests.
  late final SyncFolderSafClient _saf;

  /// The directory a SAF document is copied into before a tag write or a
  /// cross-folder move. Injectable for tests, which have no path_provider.
  late final Future<Directory> Function() _tempDirectory;

  /// Reactivates a persisted iOS security-scoped bookmark URI into a usable
  /// local directory path. Injectable for tests.
  late final Future<String?> Function(String bookmark) _activateBookmark;

  /// Opens the platform folder picker. Injectable for tests.
  late final Future<String?> Function({String? initialSafUri}) _pickDirectory;

  /// Songs whose last transfer failed are kept out of the queue for a while,
  /// so a song the server cannot serve is not re-enqueued on every sync pass.
  final DownloadFailureCooldown _failures = DownloadFailureCooldown();

  final Map<String, DownloadStatus> _downloadStatus = {};

  /// Maps song id -> `content://` document URI while using an Android SAF
  /// folder.
  final Map<String, String> _safFileUris = {};

  /// Queued tasks the platform cannot transfer right now (the wifi
  /// requirement is not met). A paused task is still queued, so it stays
  /// [DownloadStatus.enqueued]; this set is what tells the two apart for the
  /// settings display.
  final Set<String> _paused = {};

  /// The collections the user asked to keep offline, loaded from
  /// `collection_download` at [init]. The popup sync button reads this, so a
  /// restart must not forget a request the files still carry.
  final Set<(SyncCollectionType, String)> _syncedCollections = {};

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
    Future<({DownloadMode mode, Map<String, String> params})?> Function(
      String songId,
    )?
    localFormat,
    Future<String> Function()? defaultDir,
    Future<String?> Function()? androidBase,
    Future<void> Function()? cancelGroup,
    void Function()? syncPass,
    Future<({BaseDirectory base, String directory})> Function()? taskLocation,
    SyncFolderSafClient? saf,
    Future<Directory> Function()? tempDirectory,
    Future<String?> Function(String bookmark)? activateBookmark,
    Future<String?> Function({String? initialSafUri})? pickDirectory,
  }) : _client = client ?? http.Client(),
       _saveBytes = saveBytes ?? saveBytesToDisk,
       _enqueue = enqueue ?? ((task) => FileDownloader().enqueue(task)),
       _localFormat = localFormat ?? ((id) => _localSongFormat(_db, id)) {
    // the default folder is the app's own support directory, which is where
    // every client kept the library before the setting existed
    _defaultDir =
        defaultDir ??
        () async {
          final support = await getApplicationSupportDirectory();
          return path.join(support.path, "downloaded_songs");
        };
    // scoped storage: an Android app writes to its own external files dir and
    // nowhere else without a storage permission
    _androidBase =
        androidBase ??
        () async {
          if (!Platform.isAndroid) return null;
          final dir = await getExternalStorageDirectory();
          return dir?.path;
        };
    _cancelGroup =
        cancelGroup ?? (() => FileDownloader().cancelAll(group: _taskGroup));
    _syncPass = syncPass ?? (() => update(true));
    _taskLocation =
        taskLocation ??
        () async {
          final custom = _customFolder;
          if (custom == null) {
            return (
              base: BaseDirectory.applicationSupport,
              directory: "downloaded_songs",
            );
          }
          final (base, directory, _) = await Task.split(
            filePath: path.join(custom, "song"),
          );
          return (base: base, directory: directory);
        };
    _saf = saf ?? MethodChannelSyncFolderSaf();
    _tempDirectory = tempDirectory ?? getTemporaryDirectory;
    _activateBookmark =
        activateBookmark ??
        (bookmark) async {
          final uri = await FileDownloader().uri.activate(Uri.parse(bookmark));
          if (uri == null || uri.scheme != 'file') return null;
          return uri.toFilePath();
        };
    final folderPicker = defaultFolderPicker(saf: _saf);
    _pickDirectory =
        pickDirectory ??
        ({String? initialSafUri}) => folderPicker(initialFolder: initialSafUri);
    // a song starred while favorites download is enabled belongs in the
    // offline library too, and no page has to be open for that to happen
    _favorites.addListener(_onFavoritesChanged);
  }

  String? _dir;

  /// Supplies server cover bytes for the album cover writer. Attached after
  /// construction by the provider wiring, because the CoverRepository is
  /// created after this object.
  CoverBytesLoader? coverBytes;

  /// Notifies the local library index when synced layout files/rows change
  /// outside of a scan, so its cached path map stays up to date.
  Future<void> Function()? onLayoutChanged;

  bool get _isSafFolder => _dir != null && isSafTreeUri(_dir!);

  /// Whether the folder is a plain filesystem path, which the sync reads and
  /// rewrites directly. A SAF tree goes through the provider channel instead.
  bool get _isNativeFolder => !kIsWeb && _dir != null && !_isSafFolder;

  /// The writer target for [folder]. A SAF document is materialized through
  /// [_tempDirectory], the same seam the app uses for a real provider.
  SyncFolderTarget? _folderTarget(String folder) =>
      syncFolderTargetFor(folder, saf: _saf, tempDirectory: _tempDirectory);

  /// Server song id -> folder-relative layout path (forward slashes), for the
  /// files the mapping says are on disk.
  final Map<String, String> _layoutPaths = {};

  /// The `local_songs` rows this app wrote as downloads (a non-null
  /// [db.LocalSongsTableData.serverSongId]), keyed by that id. Only these rows
  /// are the sync's to move or delete; a file the user put in the folder has
  /// no such row and is never touched.
  Future<Map<String, db.LocalSongsTableData>> _syncRows() async {
    final rows = await (_db.select(
      _db.localSongsTable,
    )..where((t) => t.serverSongId.isNotNull())).get();
    return {for (final row in rows) row.serverSongId!: row};
  }

  /// Every file under the current folder, as paths relative to the root with
  /// forward slashes.
  ///
  /// A synchronous walk on purpose: [setSyncFolder] runs this from a settings
  /// action, where a real-async listing is starved by the frame loop a
  /// `pumpAndSettle` spins. The folder is the sync's own, so the walk is small
  /// relative to the transfers the move is already doing.
  Set<String> _nativeFilesOnDisk() {
    final dir = _dir;
    if (dir == null) return const {};
    final files = <String>{};
    for (final entity in Directory(
      dir,
    ).listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      files.add(
        path.relative(entity.path, from: dir).replaceAll(path.separator, '/'),
      );
    }
    return files;
  }

  /// Reads the layout state from the mapping: a row whose file is in the folder
  /// becomes a layout path, a row whose file vanished is left out so the next
  /// sync pass re-fetches it. The row is the authority on both targets: its
  /// path is the layout path, and on an Android SAF tree the provider's
  /// document URI is the location [getPath] hands the player.
  ///
  /// [library] also keeps a legacy flat transfer file addressable (its song id
  /// has no row yet): an upgrade must be able to play a song whose layout write
  /// is still pending, instead of re-downloading it.
  Future<void> _refreshLayout({Iterable<String>? library}) async {
    _layoutPaths.clear();
    _safFileUris.clear();
    final dir = _dir;
    if (dir == null) return;
    final rows = await _syncRows();
    final Set<String> onDisk;
    final Map<String, String> safUris;
    if (_isSafFolder) {
      final entries = await _saf.listTree(dir);
      onDisk = {for (final entry in entries) entry.relativePath};
      safUris = {
        for (final entry in entries) entry.relativePath: entry.documentUri,
      };
    } else {
      onDisk = _nativeFilesOnDisk();
      safUris = const {};
    }
    for (final entry in rows.entries) {
      if (!onDisk.contains(entry.value.path)) continue;
      _layoutPaths[entry.key] = entry.value.path;
      final uri = safUris[entry.value.path];
      if (uri != null) _safFileUris[entry.key] = uri;
    }
    if (!_isSafFolder) return;
    for (final id in library ?? const <String>[]) {
      if (_layoutPaths.containsKey(id)) continue;
      // a legacy flat transfer file sits at the root under the song's flat name
      final uri = safUris[_flatName(id)];
      if (uri != null) _safFileUris[id] = uri;
    }
  }

  /// The metadata the sync cached for [id] in the `song` table, without a
  /// server request, or null when the row is not cached.
  Future<Song?> _cachedSong(String id) async {
    final row = await _db.managers.songTable
        .filter((f) => f.id(id))
        .getSingleOrNull();
    if (row == null) return null;
    return songFromDbRow(row);
  }

  /// Matches songs that are already cached in the sync folder against the
  /// offline library, so a re-sync of a folder imported from a server does
  /// not download everything from scratch.
  ///
  /// Three signals, in order of strength: an existing `song_links` row for
  /// the server song (the sync mapping, or a fuzzy match-key link made when
  /// the song was cached), the match key computed from the metadata the sync
  /// cached — the same computation the writer keys its rows with — against
  /// the indexed `local_songs.matchKey`, and the folder's server provenance:
  /// when the folder is bound to this server, the layout path the sync would
  /// write is checked directly. A match requires the file to exist in the
  /// folder at the mapped size, and a stored transfer format the current
  /// [syncQuality] no longer asks for is never skipped (the format gate runs
  /// first, the same rule [reconcileLayout] applies).
  ///
  /// Matched ids are removed from [songIds] and marked downloaded. Their
  /// mapping row is stamped with the server song id and given the exact
  /// link, so startup reconciliation and playback treat them like freshly
  /// downloaded files. Returns how many songs were matched.
  @visibleForTesting
  Future<int> matchCachedSongs(
    Set<String> songIds,
    Map<String, String> formatById,
  ) async {
    final dir = _dir;
    if (kIsWeb || dir == null || songIds.isEmpty) return 0;
    final target = _folderTarget(dir);
    if (target == null) return 0;
    final links = SongLinkRepository(database: _db);
    final provenance = FolderProvenanceRepository(database: _db);
    final boundServer = await provenance.serverForFolder(dir);
    var matched = 0;
    var stamped = 0;
    for (final id in songIds.toList()) {
      final serverConfigId = scopeServerId(id);
      if (serverConfigId == null ||
          serverConfigId == AuthRepository.localServerId) {
        continue;
      }
      // a stored format the current quality no longer asks for is re-fetched;
      // the matcher never skips on a guess
      final storedFormat = formatById[id];
      if (storedFormat != null && !await _formatMatches(storedFormat, id)) {
        continue;
      }
      final match = await _matchCachedSong(
        id: id,
        serverConfigId: serverConfigId,
        rawId: scopeRawId(id),
        target: target,
        links: links,
        viaProvenance: boundServer == serverConfigId,
      );
      if (match == null) continue;
      songIds.remove(id);
      _layoutPaths[id] = match.path;
      if (_isSafFolder) {
        final file = await target.fileAt(match.path);
        if (file != null) _safFileUris[id] = file.location;
      }
      _downloadStatus[id] = DownloadStatus.downloaded;
      final uuid = match.uuid;
      if (uuid != null) {
        // converge the row to the state a fresh download would have left it
        // in: the sync owns the file, the link table stays the linking
        // surface, and startup reconciliation marks the song downloaded
        await (_db.update(
          _db.localSongsTable,
        )..where((t) => t.uuid.equals(uuid))).write(
          db.LocalSongsTableCompanion(serverSongId: Value(id)),
        );
        await links.linkExact(
          localUuid: uuid,
          serverConfigId: serverConfigId,
          serverSongId: scopeRawId(id),
        );
        stamped++;
      }
      matched++;
      Log.trace(
        "matched song $id from the sync folder cache at '${match.path}'",
      );
    }
    if (stamped > 0) await provenance.bumpMatched(dir, stamped);
    return matched;
  }

  /// One song's tiers of [matchCachedSongs]: the existing link, then the
  /// cached metadata's match key, then the folder's provenance layout path.
  /// Returns the matched file's path and its mapping row — the row null when
  /// the file sits at the provenance path but the scanner has not indexed it
  /// yet — or null when nothing matched.
  Future<({String path, String? uuid})?> _matchCachedSong({
    required String id,
    required String serverConfigId,
    required String rawId,
    required SyncFolderTarget target,
    required SongLinkRepository links,
    required bool viaProvenance,
  }) async {
    // tier 1: the link table already answers "is this server song in the
    // folder?", exact or fuzzy
    final linkedUuid = await links.localUuidForServerSong(
      serverConfigId,
      rawId,
    );
    if (linkedUuid != null) {
      final row = await _localRowByUuid(linkedUuid);
      if (row != null && row.state == 'indexed') {
        final file = await target.fileAt(row.path);
        if (file != null && _sizeMatchesRow(row, file)) {
          return (path: row.path, uuid: row.uuid);
        }
      }
    }
    // the key and provenance tiers need the cached metadata; a song the sync
    // never cached is not matched without a server request, and a pass makes
    // none for a song it might skip
    final song = await _cachedSong(id);
    if (song == null) return null;
    // tier 2: the match key, computed exactly like the writer's row key
    final matchKey = computeMatchKey(
      artist: song.displayArtist,
      album: song.album?.name,
      title: song.title,
      durationMs: song.duration?.inMilliseconds,
    );
    final keyRows =
        await (_db.select(
              _db.localSongsTable,
            )..where(
              (t) => t.matchKey.equals(matchKey) & t.state.equals('indexed'),
            ))
            .get();
    for (final row in keyRows) {
      // a row the sync already owns is reconcileLayout's, not the matcher's
      if (row.serverSongId != null) continue;
      final file = await target.fileAt(row.path);
      if (file != null && _sizeMatchesRow(row, file)) {
        return (path: row.path, uuid: row.uuid);
      }
    }
    // tier 3: the folder is bound to this server, so the layout path the
    // sync would write is checked directly
    if (!viaProvenance) return null;
    final candidates = <String>{
      syncRelativePath(song),
      // a compressed sync always stores mp3, whatever the server reported
      syncRelativePath(song, extension: '.mp3'),
    };
    for (final relativePath in candidates) {
      final file = await target.fileAt(relativePath);
      if (file == null) continue;
      final row = await _localRowByPath(relativePath);
      if (row == null) {
        // the file is where the sync would put it but the scanner has not
        // indexed it yet: skip the download, let the next scan create the row
        return (path: relativePath, uuid: null);
      }
      if (row.state != 'indexed' || row.serverSongId != null) continue;
      if (!_durationMatchesRow(row, song)) continue;
      if (!_sizeMatchesRow(row, file)) continue;
      return (path: relativePath, uuid: row.uuid);
    }
    return null;
  }

  Future<db.LocalSongsTableData?> _localRowByUuid(String uuid) =>
      (_db.select(
        _db.localSongsTable,
      )..where((t) => t.uuid.equals(uuid))).getSingleOrNull();

  Future<db.LocalSongsTableData?> _localRowByPath(String relativePath) =>
      (_db.select(
        _db.localSongsTable,
      )..where((t) => t.path.equals(relativePath))).getSingleOrNull();

  /// The row's indexed size equals the file's: the row describes the file
  /// that is on disk. A null indexed size (never measured) does not refuse.
  bool _sizeMatchesRow(db.LocalSongsTableData row, SyncFolderFile file) {
    final size = row.fileSize;
    return size == null || size == file.size;
  }

  /// The row's duration is the song's within two seconds, the guard against
  /// matching a different recording of the same title. A null on either side
  /// does not refuse.
  bool _durationMatchesRow(db.LocalSongsTableData row, Song song) {
    final rowMs = row.durationMs;
    final songMs = song.duration?.inMilliseconds;
    if (rowMs == null || songMs == null) return true;
    return (rowMs - songMs).abs() <= 2000;
  }

  /// Walks the sync folder and fills in the download status. Runs after the
  /// boot stage so a large library cannot hold the startup screen; the status
  /// it discovers is published through [notifyListeners].
  Future<void> _reconcileInBackground() async {
    final sw = Stopwatch()..start();
    void mark(String step) {
      Log.debug("downloader init (background): $step ${sw.elapsedMilliseconds}ms");
      sw.reset();
    }
    try {
      // the folder may be one the user already kept other files in, so only a
      // file that belongs to the offline library counts as a downloaded song
      final library = await offlineSongIds();
      mark("offline song ids (${library.length})");
      await reconcileSyncFolder(library);
      mark("reconcile sync folder");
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
        if (t.status == TaskStatus.running.name) {
          _downloadStatus[t.taskId] = DownloadStatus.downloading;
        } else {
          _downloadStatus[t.taskId] = DownloadStatus.enqueued;
          if (t.status == TaskStatus.paused.name) {
            _paused.add(t.taskId);
          }
        }
      }
      mark("task rows");
      notifyListeners();
    } catch (e, st) {
      Log.debug("downloader init (background) failed: $e", e: e, st: st);
    }
  }

  /// Attaches the downloader plugin's task tracking once its handshake with
  /// the native side completes. Bounded so a plugin that never answers leaves
  /// a trace instead of a silent hang.
  Future<void> _attachTaskTracking() async {
    try {
      await FileDownloader()
          .trackTasksInGroup(_taskGroup)
          .timeout(const Duration(seconds: 30));
      Log.debug("downloader init: task tracking attached");
    } catch (e) {
      Log.debug("downloader init: task tracking not attached: $e");
    }
  }

  Future<void> init() async {
    if (kIsWeb) return;
    Log.debug("initializing song downloader...");
    // A cold start on a phone spent the whole boot budget here, so each step
    // reports its own cost: the next log names the one that is slow instead
    // of leaving it to a 15 s timeout.
    final sw = Stopwatch()..start();
    void mark(String step) {
      Log.debug("downloader init: $step ${sw.elapsedMilliseconds}ms");
      sw.reset();
    }

    _downloadFavorites =
        await _keyValue.loadBool(favoritesDownloadKey) ?? false;
    _syncQuality = syncQualityFromStored(
      await _keyValue.loadString(syncQualityKey),
    );
    mark("key values");
    // the requests survive a restart, so they are loaded before _dir exists:
    // no sync pass can then run against an empty request set and take a
    // synced collection's files for files that left the library.
    loadSyncedCollections(await _db.managers.collectionDownloadTable.get());
    mark("synced collections");
    await resolveSyncFolder();
    mark("resolve sync folder");
    await loadSyncServer();
    mark("sync server");

    if (Platform.isAndroid) {
      // the plugin's own cache dir under the support directory is not part of
      // the library, and old builds left it behind
      final applicationSupport = await getApplicationSupportDirectory();
      unawaited(
        applicationSupport.list().forEach((file) {
          if (path
              .basename(file.path)
              .startsWith("com.bbflight.background_downloader")) {
            file.delete();
          }
        }),
      );
      mark("application support");
    }

    FileDownloader().registerCallbacks(
      group: _taskGroup,
      taskStatusCallback: _statusCallback,
    );
    // trackTasks awaits the plugin's `ready` handshake with the native side,
    // which can outlive the boot budget on a cold start (it was the stage
    // that never finished). Attach it in the background and never gate the
    // stage on it; a task that completes while we wait is picked up when it
    // answers, and the download rows below already come from our database.
    unawaited(_attachTaskTracking());
    mark("register callbacks");
    // The folder walk below is the expensive half and nothing on screen needs
    // it before the app paints: the boot screen was held here while it ran.
    // It continues behind the first frame and the download status it fills
    // arrives through notifyListeners.
    unawaited(_reconcileInBackground());
  }

  /// Resolves the folder the sync writes to: the stored setting when it is
  /// usable, the app's own folder otherwise. A folder on a drive that is not
  /// mounted, a permission the OS revoked, or a folder deleted by hand must
  /// not take the library with it, so an unusable path falls back to the app's
  /// own folder for this run and the setting is kept for the next.
  ///
  /// The seam the settings tests drive: [init] continues into the download
  /// plugin, which a test run does not load.
  @visibleForTesting
  Future<void> resolveSyncFolder() async {
    _dir = await _defaultDir();
    _customFolder = null;
    _safFileUris.clear();
    final storedFolder = await _keyValue.loadString(syncFolderKey);
    if (storedFolder == null) return;
    if (isSafTreeUri(storedFolder)) {
      final validated = await _saf.validateTreeUri(storedFolder);
      switch (validated) {
        case Ok():
          _customFolder = storedFolder;
          _dir = storedFolder;
        case Err(:final error):
          Log.debug(
            "stored sync folder '$storedFolder' is not usable: $error, using the default location",
          );
      }
      return;
    }
    if (isBookmarkUri(storedFolder)) {
      final activated = await _activateBookmark(storedFolder);
      if (activated != null) {
        final validated = await validateSyncFolder(activated);
        switch (validated) {
          case Ok(:final value):
            _customFolder = storedFolder;
            _dir = value;
            return;
          case Err(:final error):
            Log.debug(
              "stored sync folder '$storedFolder' is not usable: $error, using the default location",
            );
            return;
        }
      }
      Log.debug(
        "stored sync folder '$storedFolder' could not be activated, using the default location",
      );
      return;
    }
    final validated = await validateSyncFolder(
      storedFolder,
      androidBase: await _androidBase(),
    );
    switch (validated) {
      case Ok(:final value):
        _customFolder = value;
        _dir = value;
      case Err(:final error):
        Log.debug(
          "stored sync folder '$storedFolder' is not usable: $error, using the default location",
        );
    }
  }

  /// Reconciles the sync folder on startup, on a plain folder or an Android SAF
  /// tree alike: migrates the flat `<songId>` files an older build left into
  /// the layout, then marks every library id whose file is in the folder as
  /// downloaded. A flat file whose metadata is not cached yet stays marked
  /// downloaded, so a client mid-download before the upgrade is not re-fetched.
  /// The seam a test drives without the download plugin [init] continues into.
  @visibleForTesting
  Future<void> reconcileSyncFolder(Iterable<String> library) async {
    final dir = _dir!;
    final ids = library.toSet();
    final target = _folderTarget(dir);
    if (target != null) {
      if (!_isSafFolder) await Directory(dir).create(recursive: true);
      await SyncLibraryMigrator(
        database: _db,
        folder: target,
        resolveSong: _cachedSong,
        folderRoot: dir,
      ).migrate(ids);
    }
    await _refreshLayout(library: ids);
    for (final id in ids) {
      if (_layoutPaths.containsKey(id) || _safFileUris.containsKey(id)) {
        _downloadStatus[id] = DownloadStatus.downloaded;
      }
    }
    if (_isSafFolder) return;
    _downloadStatus.addEntries(
      await Directory(dir)
          .list()
          .map(
            (f) => MapEntry(songIdFromFlatFilename(path.basename(f.path)), f),
          )
          .where(
            (e) => ids.contains(e.key) && !_downloadStatus.containsKey(e.key),
          )
          .map((e) => MapEntry(e.key, DownloadStatus.downloaded))
          .toList(),
    );
  }

  /// Reconciles the layout rows of the sync folder against the offline
  /// library, in both directions: a row whose file vanished loses the row so
  /// the song is fetched again; a row whose song left the library (or whose
  /// stored format is no longer the wanted one) loses its file and row, while
  /// a format change leaves the id queued for a fresh fetch. Kept ids are
  /// removed from [songIds]. Returns the ids whose download task record the
  /// caller must forget. Ownership is the row, so a file the user put in the
  /// folder (no row) is never touched.
  ///
  /// Works on a plain folder and an Android SAF tree: the file is deleted by
  /// its absolute path, or by the document URI the provider assigned.
  @visibleForTesting
  Future<List<String>> reconcileLayout(
    Set<String> songIds,
    Map<String, String> formatById,
  ) async {
    final forgotten = <String>[];
    if (_dir == null) return forgotten;
    await _refreshLayout();
    for (final entry in (await _syncRows()).entries) {
      final id = entry.key;
      final row = entry.value;
      if (!_layoutPaths.containsKey(id)) {
        await (_db.delete(
          _db.localSongsTable,
        )..where((t) => t.uuid.equals(row.uuid))).go();
        _downloadStatus.remove(id);
        forgotten.add(id);
        Log.debug("dropped the mapping row for vanished song $id");
        continue;
      }
      if (songIds.contains(id) && await _formatMatches(formatById[id], id)) {
        songIds.remove(id);
        _downloadStatus[id] = DownloadStatus.downloaded;
        Log.trace("found downloaded file for song $id");
        continue;
      }
      await _deleteLayoutFile(id, row);
      await (_db.delete(
        _db.localSongsTable,
      )..where((t) => t.uuid.equals(row.uuid))).go();
      _downloadStatus.remove(id);
      _layoutPaths.remove(id);
      forgotten.add(id);
      // a song still in the library (a format change) keeps its id in
      // songIds, so the wanted format is fetched again; one that left the
      // library is simply no longer enqueued
      Log.debug("deleted downloaded file for song $id");
    }
    return forgotten;
  }

  /// Deletes the file of a mapping row: by the content URI the provider
  /// assigned on a SAF tree, by its absolute layout path on a plain folder.
  Future<void> _deleteLayoutFile(String id, db.LocalSongsTableData row) async {
    if (_isSafFolder) {
      final uri = _safFileUris[id] ?? row.contentUri;
      _safFileUris.remove(id);
      if (uri != null) await _saf.deleteDocument(uri);
      return;
    }
    final dir = _dir;
    if (dir == null) return;
    final file = File(path.join(dir, path.joinAll(row.path.split('/'))));
    if (file.existsSync()) await file.delete();
  }

  /// Deletes a transfer file by the location it landed at: a document URI on a
  /// SAF tree, an absolute path on a plain folder.
  Future<void> _deleteFlatFile(String location) =>
      _deleteLocation(location, saf: _isSafFolder);

  /// Deletes [location], addressed the way the folder kind it belongs to is:
  /// a document URI through the provider when [saf], an absolute path else.
  Future<void> _deleteLocation(String location, {required bool saf}) async {
    if (saf) {
      await _saf.deleteDocument(location);
      return;
    }
    final file = File(location);
    if (await file.exists()) await file.delete();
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

  /// The flat file name a scoped [id] is written under. Scoped ids carry `:`,
  /// which Windows rejects and Android SAF rewrites to `_`, so the transfer
  /// name is percent-encoded and recoverable with [songIdFromFlatFilename].
  String _flatName(String id) => safeFlatFilename(id);

  /// Local sync exists only on native: the browser has no offline library, it
  /// hands single files to the platform. Every surface that shows local sync
  /// state gates on this flag, so the browser renders none of it.
  bool get localSyncSupported => !kIsWeb;

  @override
  String? getPath(String songId) {
    if (kIsWeb || _dir == null || !isDownloaded(songId)) return null;
    if (_isSafFolder) return _safFileUris[songId];
    final layout = _layoutPaths[songId];
    if (layout != null) {
      return path.join(_dir!, path.joinAll(layout.split('/')));
    }
    final flat = path.join(_dir!, _flatName(songId));
    return File(flat).existsSync() ? flat : null;
  }

  Timer? _updateDebounce;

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

  /// The sync pass in flight. A pass already running is joined by
  /// [updateNow] instead of started twice, so a caller can await the work the
  /// sync is already doing.
  Future<void>? _runningUpdate;

  /// Runs one sync pass and completes when it settled.
  ///
  /// [update] is fire-and-forget (the UI only marks songs stale); this is the
  /// awaited form the home page's pull-to-refresh uses. A pass already running
  /// is joined.
  Future<void> updateNow() {
    if (kIsWeb || _dir == null) return Future<void>.value();
    return _runningUpdate ??= _update();
  }

  /// Retries the downloads waiting for their failure cooldown now, then runs
  /// one sync pass to completion.
  ///
  /// The cooldown keeps a failing song out of the queue for half an hour; a
  /// deliberate refresh means the user wants everything tried again, so the
  /// markers are cleared first. Returns the number of songs whose cooldown was
  /// cleared.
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

      // the format each stored task asked the server for, keyed by song id; a
      // file is only kept if its format is the one the current setting wants
      final formatById = {
        for (final r in records)
          r.taskId: downloadFormatKeyOfUri(Uri.parse(r.task.url)),
      };

      if (!_isSafFolder) await Directory(_dir!).create(recursive: true);

      // the mapping rows the app wrote are the authority for the layout files
      // on both targets; the task records of what it dropped are forgotten
      // here, where the download plugin is available
      final forgotten = await reconcileLayout(songIds, formatById);
      for (final id in forgotten) {
        FileDownloader().database.deleteRecordWithId(id);
      }
      if (forgotten.isNotEmpty) {
        changed = true;
        await onLayoutChanged?.call();
      }

      // legacy flat transfer files: a download an older build (or a migration
      // whose metadata was not cached yet) leaves at the folder root, named by
      // its song id. They are not layout files, so the rows do not see them.
      final Map<String, String> flatFiles = {}; // flat name -> location
      if (_isSafFolder) {
        try {
          for (final entry in await _saf.listTree(_dir!)) {
            if (entry.relativePath.contains('/')) continue;
            flatFiles[entry.relativePath] = entry.documentUri;
          }
        } catch (e) {
          Log.debug("failed to list SAF sync folder '$_dir': $e");
          return;
        }
      } else {
        for (final f in await Directory(_dir!).list().toList()) {
          // a directory is not a file this app wrote, and its contents are the
          // layout's, not the transfer's
          if (f is! File) continue;
          flatFiles[path.basename(f.path)] = f.path;
        }
      }
      for (final entry in flatFiles.entries) {
        final id = songIdFromFlatFilename(entry.key);
        // a song the mapping already holds is done: its flat file is the
        // transfer this pass is looking at, and the layout write is about to
        // delete it. Reading it as a file that left the library would drop the
        // song's task record and re-download it.
        if (_layoutPaths.containsKey(id)) {
          // once the transfer's record is gone too, the file is residue of a
          // layout write whose delete failed; it is the sync's to drop
          if (formatById.containsKey(id)) continue;
          await _deleteFlatFile(entry.value);
          Log.debug("deleted leftover transfer file for song $id");
          continue;
        }
        // a file the app did not write has no task record, and the folder may be
        // one the user already kept other files in: those are not the sync's to
        // delete, however the library changes
        if (!formatById.containsKey(id)) {
          Log.debug("leaving '$id' alone: not a file this app downloaded");
          continue;
        }
        if (songIds.contains(id) && await _formatMatches(formatById[id], id)) {
          songIds.remove(id);
          if (_safFileUris[id] != entry.value ||
              _downloadStatus[id] != DownloadStatus.downloaded) {
            changed = true;
          }
          if (_isSafFolder) _safFileUris[id] = entry.value;
          _downloadStatus[id] = DownloadStatus.downloaded;
          Log.trace("found downloaded file for song $id");
          continue;
        }
        // the file left the library, or its format is not the one the setting
        // asks for: drop the file and its record; in the second case the id stays
        // in songIds, so the wanted format is fetched again
        await _deleteFlatFile(entry.value);
        FileDownloader().database.deleteRecordWithId(id);
        _safFileUris.remove(id);
        if (_downloadStatus.remove(id) != null) changed = true;
        Log.debug("deleted downloaded file for song $id");
      }

      // the layout map must not name the files the pass just deleted; the
      // library keeps a legacy flat transfer addressable, which this pass has
      // just added to the map
      await _refreshLayout(library: {...songIds, ..._downloadStatus.keys});

      for (final id in songIds.toList()) {
        final record = await FileDownloader().database.recordForId(id);
        if (record != null) {
          if (record.status.isFinalState) {
            await FileDownloader().database.deleteRecordWithId(id);
            if (_downloadStatus.remove(id) != null) changed = true;
          } else {
            songIds.remove(id);
          }
        }
      }

      // songs the folder already holds — imported from this server, or
      // matched by link, match key or provenance — are marked downloaded
      // here, so a re-sync does not download them from scratch again
      final matched = await matchCachedSongs(songIds, formatById);
      if (matched > 0) {
        changed = true;
        Log.debug(
          "matched $matched songs from the sync folder cache, "
          "${songIds.length} still need to be downloaded",
        );
      }

      if (songIds.isNotEmpty) {
        Log.debug(
          "found ${songIds.length} songs that still need to be downloaded, enqueuing...",
        );
      }

      final tasks = <DownloadTask>[];
      final taskIds = <String>[];
      final now = DateTime.now();
      final location = _isSafFolder ? null : await _taskLocation();
      for (final id in songIds) {
        if (_failures.active(id, now)) {
          // a song whose last transfer failed is left out of this pass; the
          // cooldown expires and the next update() retries it
          continue;
        }
        final Uri? uri;
        try {
          uri = await downloadUriFor(id);
        } on Object catch (e, st) {
          Log.debug("can't build download uri for song $id", e: e, st: st);
          continue;
        }
        // a song whose metadata can't be resolved this round is skipped;
        // the next update() retries it
        if (uri == null) {
          continue;
        }
        tasks.add(_buildDownloadTask(id, uri, location));
        taskIds.add(id);
      }

      final result = await FileDownloader().enqueueAll(tasks);
      for (final i in taskIds.indexed) {
        // taskIds is built alongside tasks, so the enqueue result indexes line
        // up with the ids; indexing songIds would shift after a skipped song.
        if (result[i.$1] && !_downloadStatus.containsKey(i.$2)) {
          _downloadStatus[i.$2] = DownloadStatus.enqueued;
          changed = true;
        }
      }
      if (changed) notifyListeners();
    } finally {
      _runningUpdate = null;
    }
  }

  DownloadTask _buildDownloadTask(
    String id,
    Uri uri,
    ({BaseDirectory base, String directory})? location,
  ) {
    if (_isSafFolder) {
      return UriDownloadTask(
        group: _taskGroup,
        url: uri.toString(),
        httpRequestMethod: "GET",
        allowPause: false,
        directoryUri: Uri.parse(_dir!),
        filename: _flatName(id),
        requiresWiFi: true,
        taskId: id,
        updates: Updates.status,
        retries: 5,
      );
    }
    return DownloadTask(
      group: _taskGroup,
      url: uri.toString(),
      httpRequestMethod: "GET",
      allowPause: true,
      baseDirectory: location!.base,
      directory: location.directory,
      filename: _flatName(id),
      requiresWiFi: true,
      taskId: id,
      updates: Updates.status,
      retries: 5,
    );
  }

  SyncQuality _syncQuality = defaultSyncQuality;

  /// The format the offline library stores songs in. The sync flow and the
  /// per-song download read this; the settings toggle writes it through
  /// [setSyncQuality].
  SyncQuality get syncQuality => _syncQuality;

  /// Sets the offline-library storage quality. Changing it re-runs the sync:
  /// files already stored in the old format are re-fetched in the new one, so
  /// the offline library ends up in the format the user asked for.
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
    update(true);
    return const Result.ok(null);
  }

  /// The folder the user picked, absolute. Null when the library is in the
  /// app's own folder, which is the state every client had before the setting
  /// existed.
  String? _customFolder;

  /// The folder the sync writes to. Null before [init] has resolved it, so a
  /// page shows nothing until the app actually has a folder.
  String? get syncFolder => _dir;

  /// Whether the library is in the app's own folder.
  bool get syncFolderIsDefault => _customFolder == null;

  /// Human-readable label for the current sync folder.
  String get syncFolderDisplay =>
      formatSyncFolderDisplay(_dir, isDefault: syncFolderIsDefault);

  /// The server the sync folder is bound to in `folder_provenance`, or null
  /// when the folder was never synced from or to a server (or the binding was
  /// forgotten). The binding is what lets a later sync match the files the
  /// folder already holds instead of downloading them again.
  Future<String?> linkedServerConfigId() async {
    final dir = _dir;
    if (kIsWeb || dir == null) return null;
    return FolderProvenanceRepository(database: _db).serverForFolder(dir);
  }

  /// The display label of the server the folder is bound to, or null without
  /// a binding. A bound server that left the registry falls back to its raw
  /// id: the binding still means something even when the name is gone.
  Future<String?> linkedServerName() async {
    final serverId = await linkedServerConfigId();
    if (serverId == null) return null;
    for (final server in _auth.servers) {
      if (server.id == serverId) return server.label;
    }
    return serverId;
  }

  /// Drops the folder's server binding. The files stay; the next sync simply
  /// downloads what it cannot match again.
  Future<void> forgetFolderLink() async {
    final dir = _dir;
    if (kIsWeb || dir == null) return;
    await FolderProvenanceRepository(database: _db).forget(dir);
    notifyListeners();
  }

  String? _syncServerConfigId;

  /// The servers the sync folder can cache from: every authenticated
  /// non-local server in registry order, as (id, label) pairs for the picker.
  List<({String id, String label})> syncServerOptions() => [
    for (final server in _auth.servers)
      if (!server.isLocal &&
          server.id != AuthRepository.localServerId &&
          _auth.isServerAuthenticated(server.id))
        (id: server.id, label: server.label),
  ];

  /// The server config id the sync folder caches, or null when no server was
  /// picked yet. The synced library is a cache of ONE server: every synced
  /// file is that server's item made local, and its star state, playlist
  /// slots and relations come from that server's view.
  String? get syncServerConfigId => _syncServerConfigId;

  /// Reads the sync-server choice back. An absent key is inferred from the
  /// folder's provenance binding — the downloader's own record of where the
  /// folder was synced from — so an existing folder keeps its server on the
  /// first launch after the picker existed. Without a binding the folder
  /// stays unscoped: its files are custom until a server is picked or a sync
  /// records one.
  @visibleForTesting
  Future<void> loadSyncServer() async {
    if (kIsWeb) return;
    _syncServerConfigId = await _keyValue.loadString(syncServerKey);
    if (_syncServerConfigId != null || _dir == null) return;
    final provenance = await FolderProvenanceRepository(
      database: _db,
    ).serverForFolder(_dir!);
    if (provenance == null) return;
    _syncServerConfigId = provenance;
    await _keyValue.store(syncServerKey, provenance);
  }

  /// Whether the cache holds files belonging to [serverId] — mapping rows
  /// scoped to it or `song_links` rows of it — so changing the sync server
  /// needs the user's decision for them: keep as custom files, or clear and
  /// re-sync. The UI surfaces the decision once; nothing here guesses.
  Future<bool> syncServerCacheConflict(String serverId) async {
    final rows = await (_db.select(
      _db.localSongsTable,
    )..where((t) => t.serverSongId.isNotNull())).get();
    if (rows.any((r) => scopeServerId(r.serverSongId!) == serverId)) {
      return true;
    }
    final links = await (_db.select(
      _db.songLinksTable,
    )
          ..where((t) => t.serverConfigId.equals(serverId))
          ..limit(1))
        .get();
    return links.isNotEmpty;
  }

  /// Stores [serverId] as the server the sync folder caches. When the
  /// previous server's cache exists, [keepCacheAsCustom] decides what
  /// happens to it: true demotes those files to custom user songs (they
  /// stay and keep playing), false deletes the files the sync wrote for them
  /// so the next pass re-syncs from the new server. Files the app did not
  /// write are never touched by either branch.
  Future<Result<void>> setSyncServer(
    String? serverId, {
    bool keepCacheAsCustom = true,
  }) async {
    if (kIsWeb) return const Result.ok(null);
    final previous = _syncServerConfigId;
    if (previous == serverId) return const Result.ok(null);
    try {
      if (serverId == null) {
        await _keyValue.remove(syncServerKey);
      } else {
        await _keyValue.store(syncServerKey, serverId);
      }
      if (previous != null) {
        if (keepCacheAsCustom) {
          await _db.demoteServerCache(previous);
        } else {
          await clearServerCacheFiles(previous);
        }
      }
    } on Exception catch (e) {
      return Result.error(e);
    }
    _syncServerConfigId = serverId;
    notifyListeners();
    update(true);
    return const Result.ok(null);
  }

  /// Deletes everything the sync wrote for [serverId]: the layout files and
  /// mapping rows of its songs, their legacy flat transfer files and task
  /// records — then demotes the server attribution (links, provenance, any
  /// row left behind). Only rows with a `serverSongId` scoped to [serverId]
  /// are the sync's to delete; a file the user put in the folder has no such
  /// row and is never touched.
  Future<void> clearServerCacheFiles(String serverId) async {
    final rows = await _syncRows();
    final owned = rows.entries
        .where((e) => scopeServerId(e.key) == serverId)
        .toList();
    if (owned.isEmpty) {
      await _db.demoteServerCache(serverId);
      return;
    }
    await _cancelGroup();
    final Map<String, String> safUris = {};
    if (_isSafFolder && _dir != null) {
      try {
        final children = await _saf.listChildren(_dir!);
        for (final entry in children.entries) {
          safUris[songIdFromFlatFilename(entry.key)] = entry.value;
        }
      } on Exception catch (e) {
        Log.debug("failed to list the SAF folder for the cache clear: $e");
      }
    }
    for (final entry in owned) {
      final id = entry.key;
      final row = entry.value;
      try {
        await _deleteLayoutFile(id, row);
        await (_db.delete(
          _db.localSongsTable,
        )..where((t) => t.uuid.equals(row.uuid))).go();
      } on Exception catch (e) {
        Log.debug("failed to delete the layout file of $id: $e");
      }
      try {
        if (_isSafFolder) {
          final uri = safUris[id];
          if (uri != null) await _saf.deleteDocument(uri);
        } else if (_dir != null) {
          final file = File(path.join(_dir!, _flatName(id)));
          if (file.existsSync()) await file.delete();
        }
      } on Exception catch (e) {
        Log.debug("failed to delete the flat transfer file of $id: $e");
      }
      _downloadStatus.remove(id);
      _layoutPaths.remove(id);
      try {
        await FileDownloader().database.deleteRecordWithId(id);
      } on Exception catch (_) {}
    }
    await _db.demoteServerCache(serverId);
    await _refreshLayout();
    notifyListeners();
  }

  /// Whether any local synchronization setting differs from its default.
  bool get hasCustomSettings =>
      _downloadFavorites ||
      _syncQuality != defaultSyncQuality ||
      !syncFolderIsDefault;

  /// Moves the offline library to [requested] and stores the choice. Supports
  /// filesystem paths, Android SAF tree URIs, and iOS security-scoped bookmark
  /// URIs. Files already synced move with their names (the song ids); files
  /// the app did not write stay where they are. Transfers in flight are
  /// canceled before anything moves, and the sync pass re-enqueues whatever the
  /// new folder does not hold.
  ///
  /// Asking for the app's own folder is the reset: the setting is removed,
  /// exactly as [resetSyncFolder] does.
  Future<Result<void>> setSyncFolder(String requested) async {
    if (kIsWeb) return const Result.ok(null);
    final trimmed = requested.trim();

    String? storedValue;
    late final String activeDir;
    var targetIsDefault = false;
    var targetIsSaf = false;

    if (isSafTreeUri(trimmed)) {
      final validated = await _saf.validateTreeUri(trimmed);
      switch (validated) {
        case Err(:final error):
          return Result.error(error);
        case Ok():
      }
      if (_customFolder != null && _customFolder == trimmed) {
        return const Result.ok(null);
      }
      storedValue = trimmed;
      activeDir = trimmed;
      targetIsSaf = true;
    } else if (isBookmarkUri(trimmed)) {
      final activated = await _activateBookmark(trimmed);
      if (activated == null) {
        return const Result.error(
          AppException("Cannot access selected folder"),
        );
      }
      final validated = await validateSyncFolder(activated);
      switch (validated) {
        case Err(:final error):
          return Result.error(error);
        case Ok(:final value):
          if (_dir != null && path.equals(value, _dir!)) {
            return const Result.ok(null);
          }
          storedValue = trimmed;
          activeDir = value;
      }
    } else {
      final defaultDir = await _defaultDir();
      targetIsDefault = path.equals(
        path.normalize(trimmed),
        path.normalize(defaultDir),
      );
      // the app's own folder is not one the user picks: on Android it is the
      // internal support dir, which is outside the tree scoped storage lets the
      // app write to, so the base check would refuse the app's own library
      final validated = await validateSyncFolder(
        trimmed,
        androidBase: targetIsDefault ? null : await _androidBase(),
      );
      switch (validated) {
        case Err(:final error):
          return Result.error(error);
        case Ok(:final value):
          if (_dir != null && path.equals(value, _dir!)) {
            // the folder the app is already writing to: nothing to move,
            // nothing to store, and no reason to re-run the sync
            return const Result.ok(null);
          }
          storedValue = targetIsDefault ? null : value;
          activeDir = value;
      }
    }

    final old = _dir;
    final oldIsSaf = old != null && isSafTreeUri(old);
    // the setting lands before the files move: a store that fails must
    // change nothing, while a move that fails after it is repaired by the
    // pass below re-downloading what did not arrive
    try {
      if (targetIsDefault) {
        await _keyValue.remove(syncFolderKey);
      } else {
        await _keyValue.store(syncFolderKey, storedValue!);
      }
    } on Exception catch (e) {
      return Result.error(e);
    }
    // cancel before the move: a transfer that finishes while the files are
    // moving would land in the folder the library is leaving, after the
    // move has already looked at it, and stay behind
    await _cancelGroup();
    // the songs the app wrote in the old folder: the library's, plus what the
    // sync still tracks in memory
    final owned = {...await offlineSongIds(), ..._downloadStatus.keys};
    if (old != null) {
      // only the files the app wrote move; a folder the user picked may
      // already hold their own files, which are none of the sync's business
      // the layout files are nested, so they move by their mapping row's
      // relative path, on both folder kinds; only rows (files this app wrote)
      // ever move
      final layoutCounts = await _moveLayoutFiles(
        from: old,
        to: activeDir,
        fromIsSaf: oldIsSaf,
        toIsSaf: targetIsSaf,
      );
      Log.debug(
        "moved ${layoutCounts.moved} layout files to '$activeDir', ${layoutCounts.failed} left behind",
      );
      if (!oldIsSaf && !targetIsSaf) {
        final counts = await moveSyncLibraryFiles(old, activeDir, owned);
        Log.debug(
          "moved ${counts.moved} flat synced files to '$activeDir', ${counts.failed} left behind",
        );
      } else {
        final counts = await _moveFlatTransferFiles(
          from: old,
          fromIsSaf: oldIsSaf,
          to: activeDir,
          toIsSaf: targetIsSaf,
          owned: owned,
        );
        Log.debug(
          "moved ${counts.moved} flat transfer files to '$activeDir', ${counts.failed} left behind",
        );
      }
    }
    // the app's own folder IS the default: the setting is absent there, not
    // pointed at the default path, so a fresh client behaves the same
    _customFolder = targetIsDefault ? null : storedValue;
    _dir = activeDir;
    // re-read the new folder: the rows now carry the provider's URIs (or none,
    // on a plain path), and the files that arrived are exactly the downloaded
    // songs
    await _refreshLayout(library: owned);
    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  /// Moves the layout files to [to] by their mapping row's relative path, from
  /// a plain folder or a SAF tree to either kind. Only rows move, never an
  /// arbitrary file: a folder the user picked may already hold their own music.
  /// A file that cannot move is counted as failed and left for the sync pass to
  /// re-fetch.
  Future<({int moved, int failed})> _moveLayoutFiles({
    required String from,
    required String to,
    required bool fromIsSaf,
    required bool toIsSaf,
  }) async {
    var moved = 0;
    var failed = 0;
    if (!fromIsSaf && path.equals(from, to)) return (moved: 0, failed: 0);
    if (!fromIsSaf && !Directory(from).existsSync()) {
      return (moved: 0, failed: 0);
    }
    final source = _folderTarget(from);
    final destination = _folderTarget(to);
    if (source == null || destination == null) return (moved: 0, failed: 0);
    // a synchronous create: this runs from a settings action, where a
    // real-async create is starved by the frame loop a pumpAndSettle spins
    if (!toIsSaf) Directory(to).createSync(recursive: true);

    /// Copies [relativePath] from the old folder to the new one and deletes the
    /// old copy. Null when the old folder does not hold the file.
    Future<SyncFolderFile?> moveFile(String relativePath) async {
      final file = await source.fileAt(relativePath);
      if (file == null) return null;
      MaterializedSyncFile? materialized;
      try {
        materialized = fromIsSaf
            ? await source.materialize(file.location)
            : MaterializedSyncFile(file: File(file.location), temporary: false);
        final existing = await destination.fileAt(relativePath);
        final written = await destination.writeFile(
          relativePath,
          materialized.file,
          existingLocation: existing?.location,
        );
        await _deleteLocation(file.location, saf: fromIsSaf);
        return written;
      } finally {
        if (materialized?.temporary ?? false) {
          try {
            await materialized!.file.delete();
          } catch (_) {}
        }
      }
    }

    for (final row in (await _syncRows()).values) {
      final id = row.serverSongId;
      if (id == null) continue;
      try {
        final written = await moveFile(row.path);
        if (written == null) continue;
        // the provider assigns the destination's document URI, so the row is
        // rewritten as the file moves: on a SAF tree the URI is the location,
        // on a plain folder the path is
        await (_db.update(
          _db.localSongsTable,
        )..where((t) => t.uuid.equals(row.uuid))).write(
          db.LocalSongsTableCompanion(
            contentUri: Value(toIsSaf ? written.location : null),
          ),
        );
        _layoutPaths[id] = row.path;
        if (toIsSaf) {
          _safFileUris[id] = written.location;
        } else {
          _safFileUris.remove(id);
        }
        moved++;
      } on Exception catch (e) {
        Log.debug("failed to move layout file '${row.path}': $e");
        _downloadStatus.remove(id);
        failed++;
      }
    }

    // album covers hang off the album directory, not off a song row, so they
    // are moved the same way; only a cover this app wrote has a row
    for (final cover in await _db.select(_db.syncAlbumCoversTable).get()) {
      final relativePath = '${cover.directory}/$syncAlbumCoverFileName';
      try {
        final written = await moveFile(relativePath);
        if (written != null) moved++;
      } on Exception catch (e) {
        Log.debug("failed to move the album cover '$relativePath': $e");
        failed++;
      }
    }
    return (moved: moved, failed: failed);
  }

  /// Moves the legacy flat transfer files an older build left under a song id,
  /// between a plain folder and a SAF tree. Layout files move with their mapping
  /// rows through [_moveLayoutFiles]; these have no row, so they are matched by
  /// their flat name and only for an id the library still owns. A file that
  /// cannot move is counted as failed and left for the sync pass to re-fetch.
  Future<({int moved, int failed})> _moveFlatTransferFiles({
    required String from,
    required bool fromIsSaf,
    required String to,
    required bool toIsSaf,
    required Set<String> owned,
  }) async {
    var moved = 0;
    var failed = 0;
    final transferFiles = <String, String>{}; // song id -> location it sits at
    // a song the mapping already holds has its layout file, which moves with
    // its row; a flat copy of the same id is residue, not the song's home
    final layoutIds = (await _syncRows()).keys.toSet();
    try {
      if (fromIsSaf) {
        for (final entry in (await _saf.listChildren(from)).entries) {
          final id = songIdFromFlatFilename(entry.key);
          if (!owned.contains(id) || layoutIds.contains(id)) continue;
          transferFiles[id] = entry.value;
        }
      } else {
        if (!Directory(from).existsSync()) return (moved: 0, failed: 0);
        for (final entry in Directory(from).listSync()) {
          // the root's files only: a directory is the layout's, not a transfer's
          if (entry is! File) continue;
          final id = songIdFromFlatFilename(path.basename(entry.path));
          if (!owned.contains(id) || layoutIds.contains(id)) continue;
          transferFiles[id] = entry.path;
        }
      }
      // a synchronous create: this runs from a settings action, where a
      // real-async create is starved by the frame loop a pumpAndSettle spins
      if (!toIsSaf) Directory(to).createSync(recursive: true);
      final existing = toIsSaf
          ? await _saf.listChildren(to)
          : const <String, String>{};
      for (final entry in transferFiles.entries) {
        final id = entry.key;
        try {
          if (!fromIsSaf && toIsSaf) {
            await _saf.copyFileToTree(
              sourcePath: entry.value,
              treeUri: to,
              displayName: _flatName(id),
              existingDocUri: existing[_flatName(id)],
            );
          } else if (fromIsSaf && toIsSaf) {
            await _saf.copyDocumentToTree(
              sourceDocUri: entry.value,
              destTreeUri: to,
              displayName: _flatName(id),
              existingDocUri: existing[_flatName(id)],
            );
          } else {
            await _saf.copyDocumentToFile(
              sourceDocUri: entry.value,
              destPath: path.join(to, _flatName(id)),
            );
          }
          await _deleteLocation(entry.value, saf: fromIsSaf);
          moved++;
        } on Exception catch (_) {
          _downloadStatus.remove(id);
          failed++;
        }
      }
    } on Exception catch (e) {
      Log.debug(
        "failed to move the flat transfer files from '$from' to '$to': $e",
      );
      _downloadStatus.removeWhere((id, _) => owned.contains(id));
    }
    return (moved: moved, failed: failed);
  }

  /// Opens the platform's native folder picker and applies the chosen folder.
  /// Returns `true` when a folder was selected and applied, `false` when the
  /// user canceled the picker.
  Future<Result<bool>> pickSyncFolder() async {
    if (kIsWeb) return const Result.ok(false);
    final String? chosen;
    try {
      chosen = await _pickDirectory(
        initialSafUri: _customFolder != null && isSafTreeUri(_customFolder!)
            ? _customFolder
            : null,
      );
    } on Exception catch (e) {
      return Result.error(e);
    }
    if (chosen == null) return const Result.ok(false);
    final result = await setSyncFolder(chosen);
    return switch (result) {
      Ok() => const Result.ok(true),
      Err(:final error) => Result.error(error),
    };
  }

  /// Puts the library back in the app's own folder and forgets the custom
  /// setting. The files move back the same way they moved out.
  Future<Result<void>> resetSyncFolder() async {
    if (_customFolder == null) return const Result.ok(null);
    return setSyncFolder(await _defaultDir());
  }

  /// Resets favorites sync, sync quality, and sync folder to their defaults.
  /// Favorite-only files are pruned before moving back from a custom folder so
  /// they are neither copied back needlessly nor orphaned in the old folder.
  Future<Result<void>> resetSyncSettings() async {
    if (kIsWeb) return const Result.ok(null);
    try {
      await _keyValue.store(favoritesDownloadKey, false);
      await _keyValue.store(syncQualityKey, defaultSyncQuality.name);
    } on Exception catch (e) {
      return Result.error(e);
    }
    _downloadFavorites = false;
    _syncQuality = defaultSyncQuality;

    if (_customFolder != null) {
      await _cancelGroup();
      final keep = await offlineSongIds();
      final rows = await _syncRows();
      final pruneIds = <String>{
        ..._downloadStatus.keys.where((id) => !keep.contains(id)),
        ...rows.keys.where((id) => !keep.contains(id)),
      };
      var dbChanged = false;
      if (pruneIds.isNotEmpty && _dir != null) {
        final transferFiles = _isSafFolder
            ? await _saf
                  .listChildren(_dir!)
                  .then(
                    (children) => {
                      for (final entry in children.entries)
                        songIdFromFlatFilename(entry.key): entry.value,
                    },
                  )
            : const <String, String>{};
        for (final id in pruneIds) {
          // the layout file belongs to the row, whichever folder holds it
          final row = rows[id];
          if (row != null) {
            try {
              await _deleteLayoutFile(id, row);
              await (_db.delete(
                _db.localSongsTable,
              )..where((t) => t.uuid.equals(row.uuid))).go();
              dbChanged = true;
            } on Exception catch (e) {
              Log.debug("failed to prune the layout file of $id: $e");
            }
          }
          // and a legacy flat transfer file of the same song
          try {
            if (_isSafFolder) {
              final uri = transferFiles[id];
              if (uri != null) await _saf.deleteDocument(uri);
            } else {
              final file = File(path.join(_dir!, _flatName(id)));
              if (file.existsSync()) file.deleteSync();
            }
          } on Exception catch (e) {
            Log.debug("failed to prune the flat transfer file of $id: $e");
          }
          _layoutPaths.remove(id);
          _safFileUris.remove(id);
          _downloadStatus.remove(id);
        }
        if (dbChanged) {
          await onLayoutChanged?.call();
        }
      }
      final folderResult = await setSyncFolder(await _defaultDir());
      switch (folderResult) {
        case Err(:final error):
          notifyListeners();
          return Result.error(error);
        case Ok():
          return const Result.ok(null);
      }
    }

    notifyListeners();
    _syncPass();
    return const Result.ok(null);
  }

  /// Where a task writes. The default location stays `applicationSupport` +
  /// `downloaded_songs`: that is the path every existing client's records
  /// point at, and the plugin resolves it itself. A folder the user picked is
  /// an absolute path, so the task is split with the plugin's own rule — it
  /// knows which base each platform resolves and what the `directory` field
  /// must hold for it. Injectable: the plugin's split asks path_provider,
  /// which a test run does not provide.
  late final Future<({BaseDirectory base, String directory})> Function()
  _taskLocation;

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

  /// Whether [id] is asked to be kept offline as a collection. This is the
  /// request, not the state of its files: the collection's songs join the
  /// library through [offlineSongIds] and their downloads run as the sync
  /// works through it.
  bool isCollectionSynced(SyncCollectionType type, String id) =>
      _syncedCollections.contains((type, id));

  /// Loads the recorded requests into the set [isCollectionSynced] reads, so a
  /// restart returns to them. A type this build does not know (a newer version
  /// wrote it) is dropped, exactly like an unknown quality falls back to the
  /// default.
  @visibleForTesting
  void loadSyncedCollections(Iterable<db.CollectionDownloadTableData> rows) {
    for (final r in rows) {
      final type = SyncCollectionType.values.asNameMap()[r.type];
      if (type == null) continue;
      _syncedCollections.add((type, r.id));
    }
  }

  /// Adds a collection (an album, an artist) to the offline library, or takes
  /// it out. The caller has fetched the collection's songs first: the library
  /// expands a collection through the `song` rows that fetch cached, and the
  /// sync resolves each song's format from them without asking the server.
  /// Removing a collection leaves the songs a downloaded playlist still holds,
  /// exactly like un-starring a favorite.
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
    update(true);
    return const Result.ok(null);
  }

  /// The ids of every song that belongs in the offline library: the tracks of
  /// downloaded playlists, songs downloaded individually, the songs of every
  /// collection (album, artist) the user asked to keep offline and, while
  /// favorites download is enabled, every favorite song. [update] enqueues
  /// whatever is missing from this set and deletes the files of whatever left
  /// it, so this is the single place a new kind of offline song has to be
  /// added.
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
      (await _db.managers.songDownloadTable.get()).map((r) => r.songId).toSet(),
    );

    // collections asked to be kept offline, taken from the same set
    // [isCollectionSynced] answers from, so the menu label and the sync can
    // never disagree about what is requested. Their songs are the metadata the
    // app cached when the collection was opened, so this stays a pure read:
    // an album's songs are the rows of that album, an artist's are the rows
    // whose artist list names it.
    final albumIds = _syncedCollections
        .where((c) => c.$1 == SyncCollectionType.album)
        .map((c) => c.$2)
        .toList();
    if (albumIds.isNotEmpty) {
      songIds.addAll(
        (await _db.managers.songTable
                .filter((f) => f.albumId.isIn(albumIds))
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

  /// The songs whose cached artist list contains one of [artistIds]. The
  /// `artists` column is a JSON array of `{id,name}`, so the match goes through
  /// sqlite's json1 extension — the same data the row menus render.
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

  /// Snapshot of the background sync for the settings status display. The
  /// counts are taken over the library [offlineSongIds] returns, so the
  /// snapshot always agrees with what [update] would enqueue; status entries
  /// for songs that left the library (pruned by the next update) are not
  /// counted. A browser reports an empty progress.
  Future<SyncProgress> syncProgress() async {
    if (kIsWeb) return const SyncProgress();
    final library = await offlineSongIds();
    var downloaded = 0;
    var queued = 0;
    var downloading = 0;
    var paused = 0;
    String? inFlight;
    for (final entry in _downloadStatus.entries) {
      if (!library.contains(entry.key)) {
        continue;
      }
      switch (entry.value) {
        case DownloadStatus.downloaded:
          downloaded++;
        case DownloadStatus.enqueued:
          queued++;
          if (_paused.contains(entry.key)) {
            paused++;
          }
        case DownloadStatus.downloading:
          downloading++;
          // any song in flight names the target; the display shows one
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

  /// The song the display names as the current download, from the metadata
  /// the sync already cached in the `song` table. A song whose row is missing
  /// has no display name, so the progress counts stand alone.
  Future<({String title, String artist})?> _targetFor(String? id) async {
    if (id == null) return null;
    final row = await _db.managers.songTable
        .filter((f) => f.id(id))
        .getSingleOrNull();
    if (row == null) return null;
    return (title: row.title, artist: row.displayArtist);
  }

  void _statusCallback(TaskStatusUpdate status) {
    final previousStatus = _downloadStatus[status.task.taskId];
    final wasPaused = _paused.contains(status.task.taskId);
    switch (status.status) {
      case TaskStatus.enqueued:
        _paused.remove(status.task.taskId);
        _downloadStatus[status.task.taskId] = DownloadStatus.enqueued;
      case TaskStatus.running:
        _paused.remove(status.task.taskId);
        _downloadStatus[status.task.taskId] = DownloadStatus.downloading;
      case TaskStatus.complete:
        // a success ends any cooldown: the next failure starts a fresh window
        _paused.remove(status.task.taskId);
        _failures.clear(status.task.taskId);
        _downloadStatus[status.task.taskId] = DownloadStatus.downloaded;
        if (status.task case final UriTask uriTask
            when uriTask.fileUri != null) {
          _safFileUris[status.task.taskId] = uriTask.fileUri.toString();
        } else if (_isSafFolder &&
            !_safFileUris.containsKey(status.task.taskId)) {
          unawaited(_refreshSafUri(status.task.taskId));
        }
        if (_isNativeFolder || _isSafFolder) {
          unawaited(_finalizeDownload(status.task.taskId, task: status.task));
        }
      case TaskStatus.notFound || TaskStatus.failed || TaskStatus.canceled:
        // a deliberate cancel (the song left the library) is not a failure;
        // only a transfer the server refused keeps the song out of the queue
        if (status.status != TaskStatus.canceled) {
          _failures.mark(status.task.taskId);
        }
        _paused.remove(status.task.taskId);
        // a failed transcode must not leave a partial file behind;
        // download files are keyed by taskId
        _deletePartialFile(status.task.taskId, task: status.task);
        _downloadStatus.remove(status.task.taskId);
      case TaskStatus.waitingToRetry || TaskStatus.paused:
        // a paused task stays queued, so the sync pass sees it as pending;
        // the paused set marks the ones the platform cannot run right now,
        // which is the state the settings display reports as paused
        if (status.status == TaskStatus.paused) {
          _paused.add(status.task.taskId);
        } else {
          _paused.remove(status.task.taskId);
        }
        _downloadStatus[status.task.taskId] = DownloadStatus.enqueued;
    }
    // a pause keeps the song queued, so the status value alone does not show
    // the change; the paused set is part of the state the display reads
    if (previousStatus != _downloadStatus[status.task.taskId] ||
        wasPaused != _paused.contains(status.task.taskId)) {
      notifyListeners();
    }
  }

  /// The seam the tests drive the registered FileDownloader callback through:
  /// a task status update is the only source of the paused state, and no
  /// widget test loads the plugin.
  @visibleForTesting
  void taskStatusUpdate(TaskStatusUpdate update) => _statusCallback(update);

  Future<void> _refreshSafUri(String taskId) async {
    final dir = _dir;
    if (dir == null || !isSafTreeUri(dir)) return;
    try {
      final children = await _saf.listChildren(dir);
      final uri = children[_flatName(taskId)];
      if (uri != null && _dir == dir) {
        _safFileUris[taskId] = uri;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Rewrites a completed transfer into the card-4 layout with tags, then drops
  /// the flat transfer file. Works on a plain folder and an Android SAF tree: a
  /// SAF document is materialized to a temporary file for the tag write and
  /// copied back into the tree at its layout path, by the same writer.
  ///
  /// A song whose metadata is not cached (or a file that never landed) is left
  /// exactly as it is: the next scan or the startup migration picks it up with
  /// the metadata it has.
  Future<void> _finalizeDownload(String id, {Task? task}) async {
    final dir = _dir;
    if (dir == null) return;
    final target = _folderTarget(dir);
    if (target == null) return;
    String? transferLocation;
    MaterializedSyncFile? materialized;
    try {
      if (_isSafFolder) {
        transferLocation =
            switch (task) {
              final UriTask t => t.fileUri?.toString(),
              _ => null,
            } ??
            _safFileUris[id];
        if (transferLocation == null) {
          // the plugin did not report the document it wrote (a task restored
          // from a background transfer does not carry one): the transfer is at
          // the tree root under the song's flat name
          try {
            transferLocation = (await _saf.listChildren(dir))[_flatName(id)];
          } catch (_) {}
        }
        if (transferLocation == null) return;
        materialized = await target.materialize(transferLocation);
      } else {
        final flat = File(path.join(dir, _flatName(id)));
        if (!await flat.exists()) return;
        transferLocation = flat.path;
        materialized = MaterializedSyncFile(file: flat, temporary: false);
      }
      final song = await _cachedSong(id);
      if (song == null) return;
      final written =
          await SyncLibraryWriter(
            database: _db,
            folder: target,
            coverBytes: coverBytes,
            folderRoot: dir,
          ).writeSong(
            song,
            materialized.file,
            extension: detectAudioExtension(materialized.file),
          );
      if (_dir != dir) return;
      _layoutPaths[id] = written.relativePath;
      if (_isSafFolder) _safFileUris[id] = written.location;
      // the transfer file is the download's, and the layout file now holds the
      // same bytes: dropping it keeps one file per song
      await _deleteFlatFile(transferLocation);
      await onLayoutChanged?.call();
      notifyListeners();
      Log.debug(
        "moved the downloaded song $id into the layout at '${written.relativePath}'",
      );
    } catch (e, st) {
      // the flat file stays where the transfer put it: a migration at the
      // next start retries the same write with the cached metadata. The write
      // is fire-and-forget from the transfer callback, so nothing may escape
      // here — a closed database (a test, a logout racing the write) included.
      Log.debug("could not write the layout file for $id", e: e, st: st);
    } finally {
      if (materialized?.temporary ?? false) {
        try {
          await materialized!.file.delete();
        } catch (_) {}
      }
    }
  }

  void _deletePartialFile(String taskId, {Task? task}) {
    if (_dir == null) return;
    if (_isSafFolder) {
      final fromTask = switch (task) {
        final UriTask t => t.fileUri?.toString(),
        _ => null,
      };
      final uri = fromTask ?? _safFileUris.remove(taskId);
      if (uri != null) {
        Log.trace("deleting partial download for song $taskId");
        unawaited(_saf.deleteDocument(uri));
      }
      return;
    }
    final file = File(path.join(_dir!, _flatName(taskId)));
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
      if (_isSafFolder) {
        final transfer =
            _safFileUris.remove(song.id) ??
            (await _saf.listChildren(_dir!))[_flatName(song.id)];
        if (transfer != null) {
          await _saf.deleteDocument(transfer);
        }
      } else {
        final file = File(path.join(_dir!, _flatName(song.id)));
        if (file.existsSync()) {
          await file.delete();
        }
      }
      // the layout is where the folder actually stores the song; drop the file
      // and its mapping row so nothing points at the deleted bytes
      final layoutRow = (await _syncRows())[song.id];
      if (layoutRow != null) {
        await _deleteLayoutFile(song.id, layoutRow);
        await (_db.delete(
          _db.localSongsTable,
        )..where((t) => t.uuid.equals(layoutRow.uuid))).go();
        _layoutPaths.remove(song.id);
        _safFileUris.remove(song.id);
        await onLayoutChanged?.call();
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
    final location = _isSafFolder ? null : await _taskLocation();
    final enqueued = await _enqueue(_buildDownloadTask(song.id, uri, location));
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
    // the in-memory state is cleared even when init never created the
    // directory: a logout must not leave a synced collection behind
    Log.trace("clearing download status");
    final library = _downloadStatus.keys.toList();
    final custom = _customFolder;
    final safUris = Map<String, String>.from(_safFileUris);
    _downloadStatus.clear();
    _safFileUris.clear();
    _paused.clear();
    _syncedCollections.clear();
    // the folder setting is wiped with the rest of the database on logout, so
    // the in-memory copy must not outlive the account that set it
    _customFolder = null;
    // the library is gone, so nothing has failed; a fresh library starts
    // with every song eligible again
    _failures.clearAll();
    notifyListeners();
    if (_dir == null) return;
    try {
      if (custom != null) {
        if (isSafTreeUri(custom)) {
          for (final id in library) {
            final uri = safUris[id];
            if (uri != null) {
              unawaited(_saf.deleteDocument(uri));
            }
          }
        } else {
          // the user picked this folder: the app deletes the files it wrote
          // there (layout files by their row, legacy transfers by song id),
          // never the folder it does not own
          await _refreshLayout();
          final rows = await _syncRows();
          for (final id in {...library, ...rows.keys}) {
            final layout = _layoutPaths[id];
            if (layout != null) {
              final layoutFile = File(
                path.join(_dir!, path.joinAll(layout.split('/'))),
              );
              if (layoutFile.existsSync()) {
                unawaited(layoutFile.delete());
              }
              _layoutPaths.remove(id);
            }
            final file = File(path.join(_dir!, _flatName(id)));
            if (file.existsSync()) {
              unawaited(file.delete());
            }
            final row = rows[id];
            if (row != null) {
              unawaited(
                (_db.delete(
                  _db.localSongsTable,
                )..where((t) => t.uuid.equals(row.uuid))).go(),
              );
            }
          }
        }
        // the setting is gone with the database, so the app goes back to its
        // own folder for the next account
        _dir = await _defaultDir();
      } else {
        Log.trace("deleting song download directory");
        await Directory(_dir!).delete(recursive: true);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _favorites.removeListener(_onFavoritesChanged);
    super.dispose();
  }

  /// The format the current [syncQuality] asks for [id] to be stored in, from
  /// the metadata the sync already cached. [SyncQuality.best] is the original
  /// bytes for every source, so it needs no metadata. Null when the row is not
  /// cached: the sync's own passes never ask the server, and a file is not
  /// re-fetched on a guess.
  Future<({DownloadMode mode, Map<String, String> params})?> _wantedFormat(
    String id,
  ) async {
    if (_syncQuality == SyncQuality.best) {
      return (mode: DownloadMode.plain, params: const <String, String>{});
    }
    return _localFormat(id);
  }

  /// Builds the download URL for a song. The format follows the current
  /// [syncQuality]: [SyncQuality.best] fetches the original file, the highest
  /// quality the server has; [SyncQuality.compressed] keeps the existing rule,
  /// where an mp3 source is fetched as its own bytes and every other source is
  /// transcoded server-side to mp3 at 320 kbps (the highest the server
  /// produces on the fly), so a saved file is never a format a player cannot
  /// open. The format is decided from the metadata the sync already cached in
  /// the `song` table; the server is asked only for a song whose row is
  /// missing, so a collection sync makes no metadata request per song. When
  /// [choice] is given the URL is built straight from its mode and params,
  /// with no metadata round-trip. Returns null when the song metadata can't be
  /// resolved from the server.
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
      case Err(:final error):
        Log.debug("can't resolve metadata for song $id");
        // the server says the song is gone: the cached file stops being a
        // server item and is demoted to a custom user file
        if (error is SubsonicException &&
            error.code == SubsonicErrorCode.notFound) {
          await demoteGoneSong(id);
        }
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

  /// Demotes the cached song [id] to a custom user file: deletes the
  /// `song_links` rows of the song and nulls `local_songs.serverSongId`, so
  /// the file renders and plays as its own song instead of a ghost server
  /// item. The file itself is never touched. Used when the server reports the
  /// song as gone (notFound), and by the sync-server change when the user
  /// chose to keep the existing cache.
  @visibleForTesting
  Future<void> demoteGoneSong(String id) async {
    final serverId = scopeServerId(id);
    if (serverId == null || serverId == AuthRepository.localServerId) return;
    final rawId = scopeRawId(id);
    await _db.transaction(() async {
      await (
        _db.delete(_db.songLinksTable)
          ..where(
            (t) =>
                t.serverConfigId.equals(serverId) &
                t.serverSongId.equals(rawId),
          )
      ).go();
      await (
        _db.update(_db.localSongsTable)
          ..where((t) => t.serverSongId.equals(id))
      ).write(const db.LocalSongsTableCompanion(serverSongId: Value(null)));
    });
    Log.debug("demoted song $id to a custom file: the server no longer has it");
  }

  /// Whether the bytes a stored task produced match the format the current
  /// [syncQuality] asks for. [storedKey] was read from the task URL, not its
  /// signature, so this compares the format, not the auth fields. A task whose
  /// format can't be read, or a song whose metadata is not cached, is left in
  /// place: a pass over the stored files never asks the server, and a file is
  /// not re-fetched on a guess.
  Future<bool> _formatMatches(String? storedKey, String id) async {
    if (storedKey == null) return true;
    final wanted = await _wantedFormat(id);
    if (wanted == null) return true;
    return downloadFormatKey(mode: wanted.mode, params: wanted.params) ==
        storedKey;
  }

  /// Builds the transfer URL for [id] in [mode] with [params], signed for the
  /// connection of the server owning [id] (the active server for an unscoped
  /// id).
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
        "crossonic-save-${safeFlatFilename(song.id)}-${DateTime.now().microsecondsSinceEpoch}",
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

/// The format the sync already decided for [id] from its own cache: the
/// playlist and favorites sync store `contentType` and `bitRate` for every
/// song the app has seen, which is exactly what [determineDownloadMode] needs.
/// `suffix` is not stored, so a row without a content type is not trusted and
/// the server is asked. Pure: one indexed read, no network.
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
