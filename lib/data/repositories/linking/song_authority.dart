/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;

const _localPrefix = 'local:';

/// Resolves which side owns the metadata of a merged song list.
///
/// The metadata authority rule: a server-known song takes the server's
/// metadata, and local-only music keeps the local file's metadata. A display
/// view model is a [Song]; local songs carry ids `local:<uuid>` and server
/// songs carry `serverId:rawId` (see `server_scoped_id.dart`).
///
/// A local id is server-known when the link table maps it to a server song.
/// The local entry is then dropped when the server entry is already in the
/// display list, or replaced by the stored server row when its metadata is
/// cached. When the server metadata is not cached, the local entry is kept, so
/// a server-known file still renders offline.
class SongAuthority {
  final db.Database _database;
  final SongLinkRepository _links;
  final SongRepository _songs;

  SongAuthority({
    required this._database,
    required this._links,
    required this._songs,
  });

  /// Returns the authoritative list of [display] with the display order kept.
  Future<List<Song>> resolve(List<Song> display) async {
    final serverIds = {for (final song in display) song.id};
    final result = <Song>[];
    for (final song in display) {
      if (!song.id.startsWith(_localPrefix)) {
        result.add(song);
        continue;
      }
      final links = await _links.serverSongsForLocal(scopeRawId(song.id));
      if (links.isEmpty) {
        result.add(song);
        continue;
      }
      final scopedIds = [
        for (final link in links)
          scopeId(link.serverConfigId, link.serverSongId),
      ];
      if (scopedIds.any(serverIds.contains)) {
        continue;
      }
      db.SongTableData? row;
      for (final scoped in scopedIds) {
        row =
            await (_database.select(_database.songTable)
                  ..where((t) => t.id.equals(scoped))
                  ..limit(1))
                .getSingleOrNull();
        if (row != null) break;
      }
      result.add(row == null ? song : _songs.songFromDBModel(row));
    }
    return result;
  }
}
