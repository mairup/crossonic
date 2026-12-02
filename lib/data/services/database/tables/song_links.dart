/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/services/database/tables/local_songs.dart';
import 'package:drift/drift.dart';

/// The link table records which local file is the same recording as which
/// server song on which server. Links come from two sources: the exact mapping
/// a sync download writes, and the fuzzy match-key lookup for files that were
/// already in the folder.
@TableIndex(
  name: 'song_links_server_song',
  columns: {#serverConfigId, #serverSongId},
  unique: true,
)
@TableIndex(name: 'song_links_local', columns: {#localUuid})
class SongLinksTable extends Table {
  /// The local file this server song is the same recording of.
  late final localUuid = text().references(
    LocalSongsTable,
    #uuid,
    onDelete: KeyAction.cascade,
  )();

  /// The server registry id the song belongs to.
  late final serverConfigId = text()();

  /// The RAW server song id (not namespaced; the app namespaces ids as
  /// `serverId:rawId` in server_scoped_id.dart).
  late final serverSongId = text()();
  late final linkedAt = dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {localUuid, serverConfigId};

  @override
  String? get tableName => 'song_links';
}
