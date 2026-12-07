/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/services/database/converters/string_list_converter.dart';
import 'package:drift/drift.dart';

@TableIndex(name: 'local_songs_path', columns: {#path}, unique: true)
@TableIndex(name: 'local_songs_album', columns: {#album, #albumArtist})
@TableIndex(name: 'local_songs_artist', columns: {#artist})
@TableIndex(name: 'local_songs_server_song', columns: {#serverSongId}, unique: true)
@TableIndex(name: 'local_songs_match_key', columns: {#matchKey})
// Annotation-only index (no schema bump — S1 owns schema 20): an index on
// `local_songs.genre` for genre-scoped queries. Fresh databases create it with
// the table; databases already on schema 20 pick it up at the next schema bump,
// when it lands in a migration step like any other index.
@TableIndex(name: 'local_songs_genre', columns: {#genre})
class LocalSongsTable extends Table {
  late final uuid = text()();
  late final contentUri = text().nullable()();

  /// The server song id this local file was downloaded from, or null for a
  /// file that was already in the folder. The sync writes it so the mapping
  /// server song -> local file is authoritative and survives a rescan: the
  /// scanner keeps the value when it re-indexes the file at the same path.
  late final serverSongId = text().nullable()();

  /// Normalized match key of (artist, album, title, duration rounded to
  /// seconds). Maintained by the scanner and used for exactly one indexed
  /// lookup per server add event.
  late final matchKey = text().nullable()();
  late final path = text()();
  late final title = text().nullable()();
  late final artist = text().nullable()();
  late final artists = text()
      .map(const StringListConverter())
      .clientDefault(() => "[]")();
  late final album = text().nullable()();
  late final albumArtist = text().nullable()();
  late final discNumber = integer().nullable()();
  late final trackNumber = integer().nullable()();
  late final year = integer().nullable()();
  late final genre = text().nullable()();
  late final durationMs = integer().nullable()();
  late final codec = text().nullable()();
  late final bitrate = integer().nullable()();
  late final sampleRate = integer().nullable()();
  late final hasCover = boolean().clientDefault(() => false)();
  late final coverId = text().nullable()();
  late final state = text().clientDefault(() => "indexed")();
  late final lastModified = dateTime()();
  late final fileSize = integer().nullable()();
  late final scannedAt = dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {uuid};

  @override
  String? get tableName => "local_songs";
}
