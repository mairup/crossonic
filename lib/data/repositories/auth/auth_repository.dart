/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crossonic/data/repositories/auth/auth_state.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage_linux.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage_secure_storage.dart';
import 'package:crossonic/data/repositories/auth/exceptions.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/converters/artist_ref_list_converter.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/exceptions.dart';
import 'package:crossonic/data/services/opensubsonic/models/opensubsonic_extension_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_info.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/data/services/permissions/local_network_permission.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';

class AuthRepository extends ChangeNotifier {
  final SubsonicService _openSubsonicService;
  final KeyValueRepository _keyValue;
  final Database _database;
  final EncryptedStorage _storage;

  final List<ServerConfig> _servers = [];
  final Map<String, AuthState> _authStates = {};
  final Map<String, ServerFeatures> _serverFeatures = {};
  String? _activeServerId;

  ValueNotifier<ServerFeatures> serverFeatures = ValueNotifier(
    ServerFeatures(),
  );

  Connection get con => connectionFor(_requireActiveServerId());

  Uri? get serverUri => _activeServer?.uri;

  List<ServerConfig> get servers => List.unmodifiable(_servers);

  String? get activeServerId => _activeServerId;

  AuthRepository({
    required this._openSubsonicService,
    required KeyValueRepository keyValueRepository,
    required this._database,
    EncryptedStorage? storage,
  }) : _keyValue = keyValueRepository,
       _storage =
           storage ??
           (kIsWeb || !Platform.isLinux
               ? EncryptedStorageSecureStorage()
               : EncryptedStorageLinux(keyValueRepo: keyValueRepository));

  // legacy single-server keys, migrated to the registry in loadState
  static const _legacyServerUriKey = "server_uri";
  static const _legacyServerFeaturesKey = "server_features";
  static const _legacyMusicFoldersKey = "music_folders.selected";

  static const _serverConfigsKey = "server_configs";
  static const _activeServerIdKey = "active_server_id";

  // set once the pre-scoping rows have been migrated, so later startups do not
  // rescan the tables for unscoped ids
  static const _unscopedRowsMigratedKey = "db.unscoped_rows_migrated";

  static String _featuresKey(String id) => "server_features_$id";
  static String _musicFoldersKey(String id) => "music_folders.selected_$id";

  static const String localServerId = "local";
  static final Uri localServerUri = Uri.parse("local://local");

  static ServerFeatures localServerFeatures() => ServerFeatures(
    isOpenSubsonic: true,
    isCrossonic: true,
    loadedExtensions: true,
  );

  ServerConfig? get _activeServer {
    for (final server in _servers) {
      if (server.id == _activeServerId) return server;
    }
    return null;
  }

  String _requireActiveServerId() {
    final id = _activeServerId;
    if (id == null) throw UnauthenticatedException();
    return id;
  }

  ServerConfig _requireServer(String id) {
    for (final server in _servers) {
      if (server.id == id) return server;
    }
    throw ArgumentError.value(id, "id", "unknown server");
  }

  Future<void> loadState() async {
    Log.debug("loading auth state...");
    final rawConfigs = await _keyValue.loadRawList(_serverConfigsKey);
    if (rawConfigs == null) {
      await _migrateLegacyState();
    } else {
      _servers.clear();
      _authStates.clear();
      _serverFeatures.clear();
      for (final entry in rawConfigs) {
        // a malformed entry is dropped with a log; it must not take the
        // rest of the registry — or startup itself — down with it
        try {
          if (entry is! Map<String, dynamic>) {
            throw FormatException(
              "server config entry is not an object",
              entry,
            );
          }
          _servers.add(ServerConfig.fromJson(entry));
        } catch (e, st) {
          Log.warn(
            "dropping malformed server config entry: $entry",
            e: e,
            st: st,
          );
        }
      }
      for (final server in _servers) {
        // per-server state loading is guarded: a corrupt auth state or
        // features blob makes that server look logged out, while the
        // other servers — and startup — continue. Nothing is deleted.
        try {
          final state = await AuthState.loadFor(_storage, server.id);
          if (state != null) _authStates[server.id] = state;
        } catch (e, st) {
          Log.warn(
            "failed to load auth state for server ${server.id}",
            e: e,
            st: st,
          );
        }
        if (server.isLocal) {
          _serverFeatures[server.id] = localServerFeatures();
        } else {
          try {
            await _loadFeatures(server.id);
          } catch (e, st) {
            Log.warn(
              "failed to load features for server ${server.id}",
              e: e,
              st: st,
            );
          }
        }
      }
      if (_servers.any((s) => !s.isLocal) &&
          await _keyValue.loadString(_unscopedRowsMigratedKey) == null) {
        // rows written before server scoping are adopted once; the marker keeps
        // every later startup from reading all tables to look for them
        await _migrateUnscopedDatabaseRows(_firstRealServer().id);
        await _keyValue.store(_unscopedRowsMigratedKey, "1");
      }
    }

    await _ensureLocalSource();

    final savedActiveId = await _keyValue.loadString(_activeServerIdKey);
    if (savedActiveId != null && _servers.any((s) => s.id == savedActiveId)) {
      _activeServerId = savedActiveId;
    }

    if (_servers.isNotEmpty && _activeServerId == null) {
      _activeServerId = _firstRealServer().id;
    } else if (_activeServerId != null && _activeServer == null) {
      _activeServerId = _servers.isEmpty ? null : _firstRealServer().id;
    }

    final active = _activeServer;
    if (active == null) {
      // The active server cannot be resolved. Never delete data here:
      // only an explicit user removal clears rows. The old path called
      // logout(false), which wiped the server's cached data just because
      // startup could not resolve the pointer.
      Log.warn(
        "no active server could be resolved; staying logged out without "
        "deleting any data",
      );
      _activeServerId = null;
      serverFeatures.value = ServerFeatures();
      notifyListeners();
      return;
    }
    serverFeatures.value = active.isLocal
        ? localServerFeatures()
        : _serverFeatures[active.id] ?? ServerFeatures();

    if (!active.isLocal) {
      await requestLocalNetworkPermissionIfLocal(active.uri);
    }

    notifyListeners();

    _refreshServerFeatures();
  }

  ServerConfig _firstRealServer() {
    for (final server in _servers) {
      if (!server.isLocal) return server;
    }
    return _servers.first;
  }

  Future<void> _ensureLocalSource() async {
    if (_servers.any((server) => server.isLocal)) return;
    _servers.insert(
      0,
      ServerConfig(
        id: localServerId,
        label: "Local library",
        uri: localServerUri,
        isLocal: true,
      ),
    );
    _serverFeatures[localServerId] = localServerFeatures();
    await _persistRegistry();
  }

  Future<bool> _migrateLegacyState() async {
    final uri = await _keyValue.loadString(_legacyServerUriKey);
    if (uri == null) return false;

    Log.debug("migrating legacy server state to registry...");
    final serverUri = Uri.parse(uri);
    final id = _generateId();
    final server = ServerConfig(id: id, label: serverUri.host, uri: serverUri);
    _servers
      ..clear()
      ..add(server);
    _activeServerId = id;

    final features = await _keyValue.loadObject(
      _legacyServerFeaturesKey,
      ServerFeatures.fromJson,
    );
    if (features != null) {
      await _keyValue.store(_featuresKey(id), features);
      _serverFeatures[id] = features;
    }

    final legacyFolders = await _keyValue.loadIntList(_legacyMusicFoldersKey);
    if (legacyFolders != null) {
      if (legacyFolders.isNotEmpty) {
        await _keyValue.store(_musicFoldersKey(id), legacyFolders);
      }
      await _keyValue.remove(_legacyMusicFoldersKey);
    }

    await _migrateUnscopedDatabaseRows(id);

    final rawState = await _storage.read(AuthState.storageKey);
    if (rawState != null) {
      await _storage.write(AuthState.storageKeyFor(id), rawState);
      final state = await AuthState.loadFor(_storage, id);
      if (state != null) _authStates[id] = state;
    }

    await _persistRegistry();
    await _persistActiveServerId();

    await _storage.delete(AuthState.storageKey);
    await _keyValue.remove(_legacyServerUriKey);
    await _keyValue.remove(_legacyServerFeaturesKey);

    return true;
  }

  bool _isUnscoped(String id) => !id.contains(":");

  Future<void> _migrateUnscopedDatabaseRows(String fallbackServerId) async {
    final unscopedFavs = (await _database.managers.favoritesTable.get())
        .where((r) => _isUnscoped(r.id))
        .toList();
    final unscopedPlaylists = (await _database.managers.playlistTable.get())
        .where((r) => _isUnscoped(r.id))
        .toList();
    final unscopedSongsList = (await _database.managers.songTable.get())
        .where((r) => _isUnscoped(r.id))
        .toList();
    final unscopedPlaylistSongs =
        (await _database.managers.playlistSongTable.get())
            .where((r) => _isUnscoped(r.playlistId) || _isUnscoped(r.songId))
            .toList();
    final unscopedQueueSongs = (await _database.managers.queueSongTable.get())
        .where((r) => _isUnscoped(r.songId))
        .toList();
    final unscopedPrioQueueSongs =
        (await _database.managers.priorityQueueSongTable.get())
            .where((r) => _isUnscoped(r.songId))
            .toList();
    final unscopedSongDownloads =
        (await _database.managers.songDownloadTable.get())
            .where((r) => _isUnscoped(r.songId))
            .toList();
    final unscopedCollectionDownloads =
        (await _database.managers.collectionDownloadTable.get())
            .where((r) => _isUnscoped(r.id))
            .toList();
    final unscopedScrobbles = (await _database.managers.scrobbleTable.get())
        .where((r) => _isUnscoped(r.songId))
        .toList();
    final localSongRows = await (_database.select(
      _database.localSongsTable,
    )..where((t) => t.serverSongId.isNotNull())).get();
    final unscopedLocalSongs = localSongRows
        .where((r) => _isUnscoped(r.serverSongId!))
        .toList();
    final unscopedDownloadTasks = (await _database.managers.downloadTask.get())
        .where((r) => _isUnscoped(r.taskId))
        .toList();

    if (unscopedFavs.isEmpty &&
        unscopedPlaylists.isEmpty &&
        unscopedSongsList.isEmpty &&
        unscopedPlaylistSongs.isEmpty &&
        unscopedQueueSongs.isEmpty &&
        unscopedPrioQueueSongs.isEmpty &&
        unscopedSongDownloads.isEmpty &&
        unscopedCollectionDownloads.isEmpty &&
        unscopedScrobbles.isEmpty &&
        unscopedLocalSongs.isEmpty &&
        unscopedDownloadTasks.isEmpty) {
      return;
    }

    Log.debug(
      "migrating unscoped database rows to server '$fallbackServerId'...",
    );
    // legacy rows carry no server; with the single-server history this
    // migration exists for, the only server that can have written them is the
    // first real one, so they are adopted by it

    await _database.transaction(() async {
      for (final row in unscopedFavs) {
        await _database.managers.favoritesTable.create(
          (o) => o(
            id: "$fallbackServerId:${row.id}",
            type: row.type,
            starred: row.starred,
          ),
          mode: InsertMode.insertOrIgnore,
        );
        await _database.managers.favoritesTable
            .filter((f) => f.id(row.id) & f.type(row.type))
            .delete();
      }

      for (final p in unscopedPlaylists) {
        final newId = "$fallbackServerId:${p.id}";
        final newCover =
            p.coverArt != null &&
                p.coverArt!.isNotEmpty &&
                _isUnscoped(p.coverArt!)
            ? "$fallbackServerId:${p.coverArt!}"
            : p.coverArt;
        final existing = await _database.managers.playlistTable
            .filter((f) => f.id(newId))
            .getSingleOrNull();
        if (existing != null) {
          if (p.download && !existing.download) {
            await _database.managers.playlistTable
                .filter((f) => f.id(newId))
                .update((o) => o(download: const Value(true)));
          }
        } else {
          await _database.managers.playlistTable.create(
            (o) => o(
              id: newId,
              name: p.name,
              comment: Value(p.comment),
              songCount: p.songCount,
              durationMs: p.durationMs,
              created: p.created,
              changed: p.changed,
              coverArt: Value(newCover),
              download: Value(p.download),
            ),
            mode: InsertMode.insertOrIgnore,
          );
        }
      }

      final unscopedSongs = {for (final r in unscopedSongsList) r.id: r};
      final ensuredSongs = <String>{};

      Future<void> ensureScopedSong(String serverId, String rawId) async {
        final newId = "$serverId:$rawId";
        if (!ensuredSongs.add(newId)) return;
        final src = unscopedSongs[rawId];
        if (src == null) return;
        final newCoverId = src.coverId.isNotEmpty && _isUnscoped(src.coverId)
            ? "$serverId:${src.coverId}"
            : src.coverId;
        final newAlbumId =
            src.albumId != null &&
                src.albumId!.isNotEmpty &&
                _isUnscoped(src.albumId!)
            ? "$serverId:${src.albumId!}"
            : src.albumId;
        final newArtists = src.artists
            .map(
              (a) => ArtistRef(
                id: a.id.isNotEmpty && _isUnscoped(a.id)
                    ? "$serverId:${a.id}"
                    : a.id,
                name: a.name,
              ),
            )
            .toList();
        await _database.managers.songTable.create(
          (o) => o(
            id: newId,
            coverId: newCoverId,
            title: src.title,
            displayArtist: src.displayArtist,
            artists: Value(newArtists),
            albumId: Value(newAlbumId),
            albumName: Value(src.albumName),
            genres: Value(src.genres),
            durationMs: Value(src.durationMs),
            bpm: Value(src.bpm),
            trackNr: Value(src.trackNr),
            discNr: Value(src.discNr),
            trackGain: Value(src.trackGain),
            albumGain: Value(src.albumGain),
            fallbackGain: Value(src.fallbackGain),
            originalDate: Value(src.originalDate),
            releaseDate: Value(src.releaseDate),
            contentType: Value(src.contentType),
            sampleRate: Value(src.sampleRate),
            bitRate: Value(src.bitRate),
            bitDepth: Value(src.bitDepth),
            updated: src.updated,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }

      for (final rawId in unscopedSongs.keys) {
        await ensureScopedSong(fallbackServerId, rawId);
      }

      for (final ps in unscopedPlaylistSongs) {
        final newPlaylistId = _isUnscoped(ps.playlistId)
            ? "$fallbackServerId:${ps.playlistId}"
            : ps.playlistId;
        final ownerServer = scopeServerId(newPlaylistId) ?? fallbackServerId;
        final newSongId = _isUnscoped(ps.songId)
            ? "$ownerServer:${ps.songId}"
            : ps.songId;
        if (_isUnscoped(ps.songId)) {
          await ensureScopedSong(ownerServer, ps.songId);
        }
        final alreadyPopulated =
            ps.playlistId != newPlaylistId &&
            await _database.managers.playlistSongTable
                .filter((f) => f.playlistId.id.equals(newPlaylistId))
                .exists();
        final songExists = await _database.managers.songTable
            .filter((f) => f.id(newSongId))
            .exists();
        final playlistExists = await _database.managers.playlistTable
            .filter((f) => f.id(newPlaylistId))
            .exists();
        if (!alreadyPopulated && songExists && playlistExists) {
          await _database.managers.playlistSongTable
              .filter((f) => f.id(ps.id))
              .update(
                (o) => o(
                  playlistId: Value(newPlaylistId),
                  songId: Value(newSongId),
                ),
              );
        } else {
          await _database.managers.playlistSongTable
              .filter((f) => f.id(ps.id))
              .delete();
        }
      }

      for (final qs in unscopedQueueSongs) {
        await ensureScopedSong(fallbackServerId, qs.songId);
        final newSongId = "$fallbackServerId:${qs.songId}";
        if (await _database.managers.songTable
            .filter((f) => f.id(newSongId))
            .exists()) {
          await _database.managers.queueSongTable
              .filter((f) => f.id(qs.id))
              .update((o) => o(songId: Value(newSongId)));
        } else {
          await _database.managers.queueSongTable
              .filter((f) => f.id(qs.id))
              .delete();
        }
      }

      for (final pqs in unscopedPrioQueueSongs) {
        await ensureScopedSong(fallbackServerId, pqs.songId);
        final newSongId = "$fallbackServerId:${pqs.songId}";
        if (await _database.managers.songTable
            .filter((f) => f.id(newSongId))
            .exists()) {
          await _database.managers.priorityQueueSongTable
              .filter((f) => f.id(pqs.id))
              .update((o) => o(songId: Value(newSongId)));
        } else {
          await _database.managers.priorityQueueSongTable
              .filter((f) => f.id(pqs.id))
              .delete();
        }
      }

      for (final p in unscopedPlaylists) {
        await _database.managers.playlistTable
            .filter((f) => f.id(p.id))
            .delete();
      }
      for (final rawId in unscopedSongs.keys) {
        await _database.managers.songTable.filter((f) => f.id(rawId)).delete();
      }

      for (final sd in unscopedSongDownloads) {
        await _database.managers.songDownloadTable.create(
          (o) => o(songId: "$fallbackServerId:${sd.songId}", added: sd.added),
          mode: InsertMode.insertOrIgnore,
        );
        await _database.managers.songDownloadTable
            .filter((f) => f.songId(sd.songId))
            .delete();
      }

      for (final cd in unscopedCollectionDownloads) {
        await _database.managers.collectionDownloadTable.create(
          (o) => o(
            id: "$fallbackServerId:${cd.id}",
            type: cd.type,
            added: cd.added,
          ),
          mode: InsertMode.insertOrIgnore,
        );
        await _database.managers.collectionDownloadTable
            .filter((f) => f.id(cd.id) & f.type(cd.type))
            .delete();
      }

      for (final sc in unscopedScrobbles) {
        await _database.managers.scrobbleTable.create(
          (o) => o(
            songId: "$fallbackServerId:${sc.songId}",
            startTime: sc.startTime,
            listenDurationMs: sc.listenDurationMs,
            songDurationMs: Value(sc.songDurationMs),
          ),
          mode: InsertMode.insertOrIgnore,
        );
        await _database.managers.scrobbleTable
            .filter((f) => f.songId(sc.songId) & f.startTime(sc.startTime))
            .delete();
      }

      final claimedServerSongIds = {
        for (final r in localSongRows)
          if (!_isUnscoped(r.serverSongId!)) r.serverSongId!,
      };
      for (final ls in unscopedLocalSongs) {
        final newServerSongId = "$fallbackServerId:${ls.serverSongId}";
        if (claimedServerSongIds.add(newServerSongId)) {
          await (_database.update(
            _database.localSongsTable,
          )..where((t) => t.uuid.equals(ls.uuid))).write(
            LocalSongsTableCompanion(serverSongId: Value(newServerSongId)),
          );
        } else {
          await (_database.update(_database.localSongsTable)
                ..where((t) => t.uuid.equals(ls.uuid)))
              .write(const LocalSongsTableCompanion(serverSongId: Value(null)));
        }
      }

      for (final dt in unscopedDownloadTasks) {
        final newTaskId = "$fallbackServerId:${dt.taskId}";
        var updatedObject = dt.object;
        try {
          final decoded = jsonDecode(dt.object);
          if (decoded is Map<String, dynamic>) {
            if (decoded['taskId'] is String &&
                _isUnscoped(decoded['taskId'] as String)) {
              decoded['taskId'] = newTaskId;
            }
            if (decoded['task'] is Map<String, dynamic>) {
              final taskMap = decoded['task'] as Map<String, dynamic>;
              if (taskMap['taskId'] is String &&
                  _isUnscoped(taskMap['taskId'] as String)) {
                taskMap['taskId'] = newTaskId;
              }
            }
            updatedObject = jsonEncode(decoded);
          }
        } catch (_) {}
        await _database.managers.downloadTask.create(
          (o) => o(
            taskId: newTaskId,
            type: dt.type,
            object: updatedObject,
            group: Value(dt.group),
            status: Value(dt.status),
            updated: dt.updated,
          ),
          mode: InsertMode.insertOrIgnore,
        );
        await _database.managers.downloadTask
            .filter((f) => f.taskId(dt.taskId) & f.type(dt.type))
            .delete();
      }
    });
  }

  Future<Result<void>> connect(Uri serverUri) async {
    Log.debug("connecting to new server");
    final result = await addServer(serverUri);
    switch (result) {
      case Err():
        return Result.error(result.error);
      case Ok():
        return const Result.ok(null);
    }
  }

  Future<Result<void>> addServer(Uri serverUri) async {
    Log.debug("adding server");
    for (final existing in _servers) {
      if (existing.uri == serverUri) {
        Log.debug("server is already registered, activating it");
        await setActiveServer(existing.id);
        await _refreshServerFeatures();
        return const Result.ok(null);
      }
    }
    await requestLocalNetworkPermissionIfLocal(serverUri);

    final result = await _openSubsonicService.fetchServerInfo(serverUri);
    switch (result) {
      case Err<ServerInfo>():
        if (result.error is UnexpectedResponseException) {
          return Result.error(
            InvalidServerException(
              (result.error as UnexpectedResponseException).message,
            ),
          );
        }
        return Result.error(result.error);
      case Ok<ServerInfo>():
    }
    final info = result.value;

    final passwordPingRes = await _openSubsonicService.ping(
      Connection(
        baseUri: serverUri,
        auth: AuthStatePassword(username: "x", password: "x"),
        supportsPost: false,
      ),
    );

    bool supportsPasswordAuth = true;
    switch (passwordPingRes) {
      case Err():
        if (passwordPingRes.error is SubsonicException) {
          final err = passwordPingRes.error as SubsonicException;
          supportsPasswordAuth =
              err.code != SubsonicErrorCode.authMechanismNotSupported;
        }
      case Ok():
    }
    Log.debug("password auth available: $supportsPasswordAuth");

    final tokenPingRes = await _openSubsonicService.ping(
      Connection(
        baseUri: serverUri,
        auth: AuthStateToken(username: "x", password: "x"),
        supportsPost: false,
      ),
    );

    bool supportsTokenAuth = true;
    switch (tokenPingRes) {
      case Err():
        if (tokenPingRes.error is SubsonicException) {
          final err = tokenPingRes.error as SubsonicException;
          supportsTokenAuth =
              err.code != SubsonicErrorCode.tokenAuthNotSupported &&
              err.code != SubsonicErrorCode.authMechanismNotSupported;
        }
      case Ok():
    }
    Log.debug("token auth available: $supportsTokenAuth");

    Version? crossonicVersion;
    if (info.crossonicVersion != null) {
      try {
        crossonicVersion = Version.parse(info.crossonicVersion!);
        Log.debug("crossonic version: $crossonicVersion");
      } catch (_) {
        Log.error(
          "Failed to parse crossonic version: ${info.crossonicVersion}",
        );
      }
    }

    final server = ServerConfig(
      id: _generateId(),
      label: serverUri.host,
      uri: serverUri,
    );
    _servers.add(server);
    _activeServerId = server.id;
    await _persistRegistry();
    await _persistActiveServerId();

    final features = ServerFeatures(
      isOpenSubsonic: info.isOpenSubsonic,
      isCrossonic: info.isCrossonic,
      isNavidrome: info.isNavidrome,
      supportsPasswordAuth: supportsPasswordAuth,
      supportsTokenAuth: supportsTokenAuth,
      crossonicVersion: crossonicVersion,
    );
    _serverFeatures[server.id] = features;
    serverFeatures.value = features;

    // calls persistState and notifyListeners
    await _loadOpenSubsonicExtensions(serverId: server.id);

    return const Result.ok(null);
  }

  Future<void> removeServer(String id) async {
    Log.debug("removing server $id");
    if (_servers.any((server) => server.id == id && server.isLocal)) return;
    final index = _servers.indexWhere((s) => s.id == id);
    if (index == -1) return;

    await _database.clearServerData(id);
    await _storage.delete(AuthState.storageKeyFor(id));
    await _keyValue.remove(_featuresKey(id));
    await _keyValue.remove(_musicFoldersKey(id));

    final wasActive = _activeServerId == id;
    _servers.removeAt(index);
    _authStates.remove(id);
    _serverFeatures.remove(id);

    if (wasActive) {
      if (_servers.isEmpty) {
        _activeServerId = null;
        serverFeatures.value = ServerFeatures();
      } else {
        // the remaining active server is the first one a user can log into;
        // when none is left the app keeps working on the local library
        final next = _firstRealServer();
        _activeServerId = next.id;
        serverFeatures.value = next.isLocal
            ? localServerFeatures()
            : await _loadFeatures(next.id);
      }
    }

    await _persistRegistry();
    await _persistActiveServerId();
    notifyListeners();
  }

  Future<void> setActiveServer(String id) async {
    final server = _requireServer(id);
    if (_activeServerId == id) return;

    _activeServerId = id;
    serverFeatures.value = server.isLocal
        ? localServerFeatures()
        : await _loadFeatures(id);
    await _persistActiveServerId();
    notifyListeners();
  }

  Future<ServerFeatures> _loadFeatures(String id) async {
    final features =
        await _keyValue.loadObject(_featuresKey(id), ServerFeatures.fromJson) ??
        ServerFeatures();
    _serverFeatures[id] = features;
    return features;
  }

  Connection connectionFor(String serverId) {
    final server = _requireServer(serverId);
    if (server.isLocal) {
      return Connection(
        baseUri: server.uri,
        auth: EmptyAuth(),
        supportsPost: false,
        serverId: server.id,
      );
    }
    final state = _authStates[serverId];
    if (state == null) throw UnauthenticatedException();
    return Connection(
      baseUri: server.uri,
      auth: state,
      supportsPost: featuresFor(serverId).formPost.contains(1),
      serverId: serverId,
    );
  }

  ServerFeatures featuresFor(String serverId) {
    final server = _requireServer(serverId);
    if (server.isLocal) return localServerFeatures();
    if (serverId == _activeServerId) return serverFeatures.value;
    return _serverFeatures[serverId] ?? ServerFeatures();
  }

  bool isServerAuthenticated(String id) {
    if (_servers.any((server) => server.id == id && server.isLocal)) {
      return true;
    }
    return _authStates.containsKey(id);
  }

  Future<Result<void>> _refreshServerFeatures() async {
    final server = _activeServer;
    if (server == null || server.isLocal) return const Result.ok(null);
    final id = server.id;
    final result = await _openSubsonicService.fetchServerInfo(server.uri);
    switch (result) {
      case Err<ServerInfo>():
        if (result.error is UnexpectedResponseException) {
          return Result.error(
            InvalidServerException(
              (result.error as UnexpectedResponseException).message,
            ),
          );
        }
        return Result.error(result.error);
      case Ok<ServerInfo>():
    }
    if (!_servers.any((s) => s.id == id)) return const Result.ok(null);
    final info = result.value;

    Version? crossonicVersion;
    if (info.crossonicVersion != null) {
      try {
        crossonicVersion = Version.parse(info.crossonicVersion!);
      } catch (_) {
        Log.error(
          "Failed to parse crossonic version: ${info.crossonicVersion}",
        );
      }
    }

    final base = _activeServerId == id
        ? serverFeatures.value
        : (_serverFeatures[id] ?? ServerFeatures());
    final updated = base.copyWith(
      isOpenSubsonic: info.isOpenSubsonic,
      isCrossonic: info.isCrossonic,
      isNavidrome: info.isNavidrome,
      crossonicVersion: crossonicVersion,
    );
    _serverFeatures[id] = updated;
    if (_activeServerId == id) {
      serverFeatures.value = updated;
    }

    // calls persistState and notifyListeners
    await _loadOpenSubsonicExtensions(serverId: id);

    return const Result.ok(null);
  }

  Future<Result<void>> loginUsernamePassword(
    String username,
    String password,
  ) async {
    final server = _activeServer;
    final id = server?.id;
    if (id == null || server == null || server.isLocal) {
      return Result.error(UnauthenticatedException());
    }
    final currentFeatures = featuresFor(id);
    AuthState auth = currentFeatures.supportsTokenAuth
        ? AuthStateToken(username: username, password: password)
        : AuthStatePassword(username: username, password: password);
    final connection = Connection(
      baseUri: server.uri,
      auth: auth,
      supportsPost: currentFeatures.formPost.contains(1),
    );

    final result = await _openSubsonicService.ping(connection);
    switch (result) {
      case Err():
        if (auth is AuthStateToken &&
            result.error is SubsonicException &&
            (result.error as SubsonicException).code ==
                SubsonicErrorCode.tokenAuthNotSupported) {
          final updated = featuresFor(id).copyWith(
            supportsTokenAuth: false,
            crossonicVersion: featuresFor(id).crossonicVersion,
          );
          _serverFeatures[id] = updated;
          if (_activeServerId == id) {
            serverFeatures.value = updated;
          }
          notifyListeners();
          return loginUsernamePassword(username, password);
        } else {
          return Result.error(result.error);
        }
      case Ok():
    }

    _authStates[id] = auth;

    await _persistState(id);

    notifyListeners();

    if (!featuresFor(id).loadedExtensions) {
      _loadOpenSubsonicExtensions(serverId: id);
    }

    return const Result.ok(null);
  }

  Future<Result<void>> loginApiKey(String apiKey) async {
    final server = _activeServer;
    final id = server?.id;
    if (id == null || server == null || server.isLocal) {
      return Result.error(UnauthenticatedException());
    }
    final connection = Connection(
      baseUri: server.uri,
      auth: AuthStateApiKey(username: "", apiKey: apiKey),
      supportsPost: featuresFor(id).formPost.contains(1),
    );
    final result = await _openSubsonicService.tokenInfo(connection);
    switch (result) {
      case Err():
        if (result.error is! SubsonicException ||
            result.error is UnauthenticatedException) {
          return Result.error(result.error);
        }
        if (result.error is SubsonicException) {
          Log.warn(
            "failed to get username by calling tokenInfo endpoint",
            e: result.error,
          );
        }
      case Ok():
    }

    _authStates[id] = AuthStateApiKey(
      username: result.tryValue?.username ?? "unknown",
      apiKey: apiKey,
    );

    await _persistState(id);

    notifyListeners();

    return const Result.ok(null);
  }

  Future<void> logout(bool keepServerUri) async {
    final id = _activeServerId;
    if (id == null || id == localServerId) {
      return;
    }
    if (keepServerUri) {
      await _database.clearServerData(id);
      await _keyValue.remove(_musicFoldersKey(id));
      _authStates.remove(id);
      await _persistState(id);
      await _persistRegistry();
      await _persistActiveServerId();
      notifyListeners();
    } else {
      await removeServer(id);
    }
  }

  Future<void> _loadOpenSubsonicExtensions({String? serverId}) async {
    final id = serverId ?? _activeServerId;
    if (id == null) return;
    ServerConfig? server;
    for (final s in _servers) {
      if (s.id == id) {
        server = s;
        break;
      }
    }
    if (server == null || server.isLocal) return;
    Log.debug("loading OpenSubsonic extensions...");
    final Result<Iterable<OpenSubsonicExtensionModel>> result;
    final state = _authStates[id];
    if (state != null) {
      result = await _openSubsonicService.getOpenSubsonicExtensions(
        connectionFor(id),
      );
    } else {
      result = await _openSubsonicService.getOpenSubsonicExtensions(
        Connection(baseUri: server.uri, auth: EmptyAuth(), supportsPost: false),
      );
    }
    if (!_servers.any((s) => s.id == id)) return;
    if (result is Ok) {
      final extensions =
          (result as Ok<Iterable<OpenSubsonicExtensionModel>>).value;
      Set<int> formPost = <int>{};
      Set<int> transcodeOffset = <int>{};
      Set<int> songLyrics = <int>{};
      Set<int> apiKeyAuthentication = <int>{};
      for (var ext in extensions) {
        switch (ext.name) {
          case "formPost":
            formPost = ext.versions.toSet();
          case "transcodeOffset":
            transcodeOffset = ext.versions.toSet();
          case "songLyrics":
            songLyrics = ext.versions.toSet();
          case "apiKeyAuthentication":
            apiKeyAuthentication = ext.versions.toSet();
        }
      }
      Log.debug("available OpenSubsonic extensions:\n${extensions.join("\n")}");
      final base = _activeServerId == id
          ? serverFeatures.value
          : (_serverFeatures[id] ?? ServerFeatures());
      final updated = base.copyWith(
        loadedExtensions: true,
        formPost: formPost,
        transcodeOffset: transcodeOffset,
        songLyrics: songLyrics,
        apiKeyAuthentication: apiKeyAuthentication,
        crossonicVersion: base.crossonicVersion,
      );
      _serverFeatures[id] = updated;
      if (_activeServerId == id) {
        serverFeatures.value = updated;
      }
    } else {
      Log.error(
        "failed to load OpenSubsonic extensions",
        e: (result as Err).error,
      );
    }
    await _persistState(id);
    notifyListeners();
  }

  Future<void> _persistRegistry() async {
    await _keyValue.store(
      _serverConfigsKey,
      _servers.map((s) => s.toJson()).toList(),
    );
  }

  Future<void> _persistActiveServerId() async {
    final id = _activeServerId;
    if (id == null) {
      await _keyValue.remove(_activeServerIdKey);
    } else {
      await _keyValue.store(_activeServerIdKey, id);
    }
  }

  Future<void> _persistState(String id) async {
    Log.trace("storing server features for $id...");
    final features = _activeServerId == id
        ? serverFeatures.value
        : (_serverFeatures[id] ?? ServerFeatures());
    _serverFeatures[id] = features;
    await _keyValue.store(_featuresKey(id), features);
    final state = _authStates[id];
    if (state != null) {
      Log.trace("storing auth state for $id...");
      await state.persistFor(_storage, id);
    } else {
      Log.trace("removing auth state for $id...");
      await AuthState.clearFor(_storage, id);
    }
  }

  String _generateId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    // RFC 4122 version 4 + variant bits
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, "0")).join();
    return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-"
        "${hex.substring(12, 16)}-${hex.substring(16, 20)}-"
        "${hex.substring(20)}";
  }

  /// A server the user can log into. The local source (#1) is always registered
  /// and needs no login, so it never counts here.
  bool get hasServer => _servers.any((server) => !server.isLocal);

  /// Whether at least one real (non-local) server is currently signed in.
  bool get hasAuthenticatedServer =>
      _servers.any((s) => !s.isLocal && _authStates.containsKey(s.id));

  /// The server a write that needs a single target (playlist create, upload)
  /// goes to: the source of the selected item when given, else the first
  /// authenticated real server, else the local source. The active server is
  /// an internal login/settings pointer and never decides write targets on
  /// its own — there is no user-facing choice of write destination.
  String? writeTargetServerId([String? itemServerId]) {
    if (itemServerId != null) return itemServerId;
    for (final s in _servers) {
      if (!s.isLocal && _authStates.containsKey(s.id)) return s.id;
    }
    for (final s in _servers) {
      if (s.isLocal) return s.id;
    }
    return null;
  }

  bool get isAuthenticated {
    final id = _activeServerId;
    return hasServer && id != null && _authStates.containsKey(id);
  }
}
