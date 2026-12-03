/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/starred2_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart';
import 'package:material_ui/material_ui.dart';

enum FavoriteType { song, album, artist }

class FavoritesRepository extends ChangeNotifier {
  final AuthRepository _auth;
  final SubsonicService _subsonic;
  final Database _db;

  final Set<(FavoriteType, String)> _favoriteIDs = {};
  int _mutationVersion = 0;
  bool _disposed = false;

  FavoritesRepository({
    required this._auth,
    required this._subsonic,
    required Database database,
  }) : _db = database {
    _auth.addListener(_load);
  }

  /// Loads cached favorites from the local database on cold start so offline
  /// and local-only sessions have favorite state before any auth notification.
  /// Awaited from the DI wiring; must not run fire-and-forget from the
  /// constructor, which would race a closing database.
  Future<void> load() async {
    final version = _mutationVersion;
    final favorites = await _db.managers.favoritesTable.get();
    if (_disposed || _mutationVersion != version) return;
    if (favorites.isEmpty) return;
    _favoriteIDs.addAll(
      favorites.map((f) => (FavoriteType.values.byName(f.type), f.id)),
    );
    notifyListeners();
  }

  Future<void> _load() async {
    _mutationVersion++;
    final favorites = await _db.managers.favoritesTable.get();
    if (_disposed) return;
    _favoriteIDs
      ..clear()
      ..addAll(
        favorites.map((f) => (FavoriteType.values.byName(f.type), f.id)),
      );
    notifyListeners();

    for (final server in _auth.servers) {
      if (_disposed) return;
      if (!_auth.isServerAuthenticated(server.id)) continue;
      await _syncServer(server.id);
    }
  }

  /// Pulls one server's starred entities and prunes the local rows that
  /// server no longer reports, leaving every other server's rows untouched.
  Future<void> _syncServer(String serverId) async {
    final Result<Starred2Model> result;
    try {
      result = await _subsonic.getStarred2(_auth.connectionFor(serverId));
    } on Exception catch (_) {
      return;
    } on ArgumentError catch (_) {
      return;
    }
    if (_disposed || result is! Ok) return;

    final songs = result.tryValue!.song ?? [];
    final albums = result.tryValue!.album ?? [];
    final artists = result.tryValue!.artist ?? [];

    String scoped(String raw) => scopeId(serverId, raw);

    final starred = (
      song: songs.map((s) => scoped(s.id)).toSet(),
      album: albums.map((a) => scoped(a.id)).toSet(),
      artist: artists.map((a) => scoped(a.id)).toSet(),
    );

    updateAll(
      songs
          .map(
            (s) =>
                (id: scoped(s.id), type: FavoriteType.song, starred: s.starred),
          )
          .followedBy(
            albums
                .map(
                  (a) => (
                    id: scoped(a.id),
                    type: FavoriteType.album,
                    starred: a.starred,
                  ),
                )
                .followedBy(
                  artists.map(
                    (a) => (
                      id: scoped(a.id),
                      type: FavoriteType.artist,
                      starred: a.starred,
                    ),
                  ),
                ),
          )
          .followedBy(_removedSinceLastSync(starred, serverId)),
    );
  }

  /// The favorites the last full sync of [serverId] still knows but the server
  /// no longer reports: a song unstarred from another client has to leave the
  /// offline library too, and only an explicit removal entry takes it out of
  /// the database the downloader reads. Only rows owned by [serverId] are
  /// considered, so a sync of one server never prunes another's favorites.
  Iterable<({FavoriteType type, String id, DateTime? starred})>
  _removedSinceLastSync(
    ({Set<String> song, Set<String> album, Set<String> artist}) starred,
    String serverId,
  ) {
    return _favoriteIDs
        .where((f) {
          final rowServer = scopeServerId(f.$2);
          if (rowServer == null) {
            // Legacy unscoped rows are superseded once a real server syncs
            // its namespaced favorites.
            return serverId != AuthRepository.localServerId;
          }
          if (rowServer != serverId) return false;
          final ids = switch (f.$1) {
            FavoriteType.song => starred.song,
            FavoriteType.album => starred.album,
            FavoriteType.artist => starred.artist,
          };
          return !ids.contains(f.$2);
        })
        .map((f) => (type: f.$1, id: f.$2, starred: null))
        // updateAll mutates the set while iterating its argument
        .toList(growable: false);
  }

  bool isFavorite(FavoriteType type, String id) {
    return _favoriteIDs.contains((type, id));
  }

  Future<Result<void>> setFavorite(
    FavoriteType type,
    String id,
    bool favorite,
  ) async {
    if (_favoriteIDs.contains((type, id)) == favorite) {
      return const Result.ok(null);
    }

    // the id is namespaced; the server only ever sees the raw part, and the
    // owning server (not necessarily the active one) gets the call
    final serverId = scopeServerId(id) ?? _auth.activeServerId;
    if (serverId == null) {
      return Result.error(UnauthenticatedException());
    }
    final Connection con;
    try {
      con = _auth.connectionFor(serverId);
    } on Exception catch (e) {
      return Result.error(e);
    } on Error catch (e) {
      return Result.error(Exception(e.toString()));
    }
    final rawId = scopeRawId(id);

    _mutationVersion++;
    if (favorite) {
      _favoriteIDs.add((type, id));
    } else {
      _favoriteIDs.remove((type, id));
    }
    notifyListeners();

    final Result<void> result;
    if (favorite) {
      result = await _subsonic.star(
        con,
        ids: [if (type == FavoriteType.song) rawId],
        albumIds: [if (type == FavoriteType.album) rawId],
        artistIds: [if (type == FavoriteType.artist) rawId],
      );
    } else {
      result = await _subsonic.unstar(
        con,
        ids: [if (type == FavoriteType.song) rawId],
        albumIds: [if (type == FavoriteType.album) rawId],
        artistIds: [if (type == FavoriteType.artist) rawId],
      );
    }

    if (result is Ok) {
      // the in-memory set already carries the optimistic change, so update()
      // would skip the write: the database row is what the offline library
      // reads, so it has to be written here
      _setFavoriteState(type, id, favorite ? DateTime.now() : null);
    } else {
      if (favorite) {
        _favoriteIDs.remove((type, id));
      } else {
        _favoriteIDs.add((type, id));
      }
      if (!_disposed) {
        notifyListeners();
      }
    }

    return result;
  }

  void update(FavoriteType type, String id, DateTime? starred) {
    if (_favoriteIDs.contains((type, id)) == (starred != null)) return;
    _setFavoriteState(type, id, starred);
  }

  void _setFavoriteState(FavoriteType type, String id, DateTime? starred) {
    _mutationVersion++;
    if (starred != null) {
      _favoriteIDs.add((type, id));
      _db.managers.favoritesTable.create(
        (o) => o(id: id, type: type.name, starred: starred),
        mode: InsertMode.replace,
      );
    } else {
      _favoriteIDs.remove((type, id));
      _db.managers.favoritesTable
          .filter((f) => f.id(id) & f.type(type.name))
          .delete();
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  void updateAll(
    Iterable<({FavoriteType type, String id, DateTime? starred})> list,
  ) {
    _mutationVersion++;
    bool changed = false;
    for (var e in list) {
      if (e.starred != null) {
        changed = _favoriteIDs.add((e.type, e.id)) || changed;
      } else {
        changed = _favoriteIDs.remove((e.type, e.id)) || changed;
      }
    }
    if (changed) {
      final favorites = list.where((e) => e.starred != null);
      _db.managers.favoritesTable.bulkCreate(
        (o) => favorites.map(
          (f) => o(id: f.id, type: f.type.name, starred: f.starred!),
        ),
        mode: InsertMode.replace,
      );
      final notFavoriteSongIDs = list
          .where((e) => e.type == FavoriteType.song && e.starred == null)
          .map((e) => e.id);
      final notFavoriteAlbumIDs = list
          .where((e) => e.type == FavoriteType.album && e.starred == null)
          .map((e) => e.id);
      final notFavoriteArtistIDs = list
          .where((e) => e.type == FavoriteType.artist && e.starred == null)
          .map((e) => e.id);
      _db.managers.favoritesTable
          .filter(
            (f) =>
                (f.type(FavoriteType.song.name) &
                    f.id.isIn(notFavoriteSongIDs)) |
                (f.type(FavoriteType.album.name) &
                    f.id.isIn(notFavoriteAlbumIDs)) |
                (f.type(FavoriteType.artist.name) &
                    f.id.isIn(notFavoriteArtistIDs)),
          )
          .delete();
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _auth.removeListener(_load);
    super.dispose();
  }
}
