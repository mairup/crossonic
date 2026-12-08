/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/repositories/subsonic/models/helpers.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:drift/drift.dart';

/// A link record: which server a cached file belongs to, and the raw song id
/// the server knows it by.
typedef SongLinkRecord = ({String serverConfigId, String serverSongId});

/// Reads and writes the rows of `song_links`, the only table that answers
/// "is this server song already in the local folder?".
class SongLinkRepository {
  static const int _queryChunkSize = 500;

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
  /// key. Batched inside one transaction so a response never triggers N+1
  /// sequential queries, and never overwrites an existing exact sync link.
  Future<void> onServerSongsAdded(
    List<ChildModel> children,
    String serverConfigId,
  ) async {
    if (children.isEmpty) return;

    final entries = <({ChildModel child, String matchKey})>[
      for (final child in children)
        (
          child: child,
          matchKey: computeMatchKey(
            artist: emptyToNull(child.artist) ?? child.displayAlbumArtist,
            album: child.album,
            title: child.title,
            durationMs: child.duration == null ? null : child.duration! * 1000,
          ),
        ),
    ];

    final uniqueKeys = {for (final e in entries) e.matchKey}.toList();
    final scopedIds = {
      for (final e in entries) scopeId(serverConfigId, e.child.id),
    }.toList();

    await _database.transaction(() async {
      final localsByKey = <String, List<db.LocalSongsTableData>>{};
      for (var i = 0; i < uniqueKeys.length; i += _queryChunkSize) {
        final end = i + _queryChunkSize;
        final chunk = uniqueKeys.sublist(
          i,
          end > uniqueKeys.length ? uniqueKeys.length : end,
        );
        final rows =
            await (_database.select(_database.localSongsTable)..where(
                  (t) => t.matchKey.isIn(chunk) & t.state.equals('indexed'),
                ))
                .get();
        for (final row in rows) {
          final key = row.matchKey;
          if (key != null) {
            localsByKey.putIfAbsent(key, () => []).add(row);
          }
        }
      }

      final exactOwners = <String, String>{};
      for (var i = 0; i < scopedIds.length; i += _queryChunkSize) {
        final end = i + _queryChunkSize;
        final chunk = scopedIds.sublist(
          i,
          end > scopedIds.length ? scopedIds.length : end,
        );
        final rows = await (_database.select(
          _database.localSongsTable,
        )..where((t) => t.serverSongId.isIn(chunk))).get();
        for (final row in rows) {
          final exact = row.serverSongId;
          if (exact != null) {
            exactOwners[exact] = row.uuid;
          }
        }
      }

      for (final entry in entries) {
        final scoped = scopeId(serverConfigId, entry.child.id);
        // Never steal a server song from a file that holds an exact sync link.
        if (exactOwners.containsKey(scoped)) continue;

        final candidates = localsByKey[entry.matchKey];
        if (candidates == null || candidates.isEmpty) continue;

        db.LocalSongsTableData? target;
        for (final candidate in candidates) {
          final exact = candidate.serverSongId;
          if (exact != null &&
              scopeServerId(exact) == serverConfigId &&
              scopeRawId(exact) != entry.child.id) {
            // Never overwrite an existing exact sync link on this server.
            continue;
          }
          target = candidate;
          break;
        }
        if (target == null) continue;

        await _upsertLinkInTx(
          localUuid: target.uuid,
          serverConfigId: serverConfigId,
          serverSongId: entry.child.id,
        );
      }
    });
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

  Future<void> _upsertLinkInTx({
    required String localUuid,
    required String serverConfigId,
    required String serverSongId,
  }) async {
    await (_database.delete(_database.songLinksTable)..where(
          (t) =>
              (t.serverConfigId.equals(serverConfigId) &
                  t.serverSongId.equals(serverSongId)) |
              (t.localUuid.equals(localUuid) &
                  t.serverConfigId.equals(serverConfigId)),
        ))
        .go();
    await _database
        .into(_database.songLinksTable)
        .insert(
          db.SongLinksTableCompanion.insert(
            localUuid: localUuid,
            serverConfigId: serverConfigId,
            serverSongId: serverSongId,
            linkedAt: DateTime.now(),
          ),
        );
  }

  Future<void> _upsertLink({
    required String localUuid,
    required String serverConfigId,
    required String serverSongId,
  }) => _database.transaction(
    () => _upsertLinkInTx(
      localUuid: localUuid,
      serverConfigId: serverConfigId,
      serverSongId: serverSongId,
    ),
  );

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

  /// All server songs [localUuid] is linked to across servers.
  Future<List<({String serverConfigId, String serverSongId})>>
  serverSongsForLocal(String localUuid) async {
    final rows = await (_database.select(
      _database.songLinksTable,
    )..where((t) => t.localUuid.equals(localUuid))).get();
    return [
      for (final row in rows)
        (serverConfigId: row.serverConfigId, serverSongId: row.serverSongId),
    ];
  }

  /// The links of every local uuid in [localUuids], batched in chunked
  /// `IN` queries: the merged display path resolves authority for whole
  /// pages of songs at once and must not pay one query per song.
  Future<Map<String, List<SongLinkRecord>>> linksForLocals(
    Iterable<String> localUuids,
  ) async {
    final ids = localUuids.toSet();
    if (ids.isEmpty) return const {};
    final result = <String, List<SongLinkRecord>>{};
    final idList = ids.toList();
    for (var i = 0; i < idList.length; i += _queryChunkSize) {
      final end = i + _queryChunkSize > idList.length
          ? idList.length
          : i + _queryChunkSize;
      final chunk = idList.sublist(i, end);
      final rows = await (_database.select(
        _database.songLinksTable,
      )..where((t) => t.localUuid.isIn(chunk))).get();
      for (final row in rows) {
        final links = result.putIfAbsent(row.localUuid, () => <SongLinkRecord>[]);
        links.add((
          serverConfigId: row.serverConfigId,
          serverSongId: row.serverSongId,
        ));
      }
    }
    return result;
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
