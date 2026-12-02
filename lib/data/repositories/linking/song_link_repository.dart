/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:drift/drift.dart';

/// Reads and writes the rows of `song_links`, the only table that answers
/// "is this server song already in the local folder?".
class SongLinkRepository {
  final db.Database _database;

  SongLinkRepository({required this._database});

  /// Rewrites the match key of [row] from its own columns, using the same
  /// album-artist fallback the scanner uses so both sides of the key stay
  /// symmetric.
  Future<void> setMatchKeyOfRow(db.LocalSongsTableData row) async {
    final matchKey = computeMatchKey(
      artist: row.artist ?? row.albumArtist,
      album: row.album,
      title: row.title,
      durationMs: row.durationMs,
    );
    await (_database.update(_database.localSongsTable)
          ..where((t) => t.uuid.equals(row.uuid)))
        .write(db.LocalSongsTableCompanion(matchKey: Value(matchKey)));
  }

  /// Links each newly added server song to the local file with the same match
  /// key. This does one indexed lookup per add event and never a library scan.
  Future<void> onServerSongsAdded(
    List<ChildModel> children,
    String serverConfigId,
  ) async {
    for (final child in children) {
      final matchKey = computeMatchKey(
        artist: child.artist ?? child.displayAlbumArtist,
        album: child.album,
        title: child.title,
        durationMs: child.duration == null ? null : child.duration! * 1000,
      );
      final local =
          await (_database.select(_database.localSongsTable)
                ..where((t) => t.matchKey.equals(matchKey))
                ..limit(1))
              .getSingleOrNull();
      if (local == null) continue;
      await _upsertLink(
        localUuid: local.uuid,
        serverConfigId: serverConfigId,
        serverSongId: child.id,
      );
    }
  }

  /// Upserts the exact download mapping the sync writer owns.
  Future<void> linkExact({
    required String localUuid,
    required String serverConfigId,
    required String serverSongId,
  }) => _upsertLink(
    localUuid: localUuid,
    serverConfigId: serverConfigId,
    serverSongId: serverSongId,
  );

  Future<void> _upsertLink({
    required String localUuid,
    required String serverConfigId,
    required String serverSongId,
  }) async {
    await _database
        .into(_database.songLinksTable)
        .insert(
          db.SongLinksTableCompanion.insert(
            localUuid: localUuid,
            serverConfigId: serverConfigId,
            serverSongId: serverSongId,
            linkedAt: DateTime.now(),
          ),
          onConflict: DoUpdate(
            (old) => db.SongLinksTableCompanion(
              serverSongId: Value(serverSongId),
              linkedAt: Value(DateTime.now()),
            ),
          ),
        );
  }

  /// The set of local uuids known to a real server, optionally restricted to
  /// one. Lets the UI mark files as backed by a server instead of guessing
  /// from the `serverSongId` column.
  Future<Set<String>> linkedLocalUuids({String? serverConfigId}) async {
    final query = _database.selectOnly(_database.songLinksTable)
      ..addColumns([_database.songLinksTable.localUuid]);
    if (serverConfigId != null) {
      query.where(
        _database.songLinksTable.serverConfigId.equals(serverConfigId),
      );
    }
    final rows = await query.get();
    return {
      for (final row in rows) row.read(_database.songLinksTable.localUuid)!,
    };
  }

  /// The server song [localUuid] is linked to. Any first row is authoritative:
  /// the unique server index makes server-side duplicates impossible.
  Future<({String serverConfigId, String serverSongId})?> serverSongForLocal(
    String localUuid,
  ) async {
    final row =
        await (_database.select(_database.songLinksTable)
              ..where((t) => t.localUuid.equals(localUuid))
              ..limit(1))
            .getSingleOrNull();
    if (row == null) return null;
    return (serverConfigId: row.serverConfigId, serverSongId: row.serverSongId);
  }

  /// The local uuid of the server song, or null when it is not in the folder.
  Future<String?> localUuidForServerSong(
    String serverConfigId,
    String serverSongId,
  ) async {
    final row =
        await (_database.select(_database.songLinksTable)
              ..where(
                (t) =>
                    t.serverConfigId.equals(serverConfigId) &
                    t.serverSongId.equals(serverSongId),
              )
              ..limit(1))
            .getSingleOrNull();
    return row?.localUuid;
  }
}
