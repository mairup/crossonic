/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/services/database/converters/artist_ref_list_converter.dart';
import 'package:crossonic/data/services/database/converters/date_converter.dart';
import 'package:crossonic/data/services/database/converters/log_level_converter.dart';
import 'package:crossonic/data/services/database/converters/string_list_converter.dart';
import 'package:crossonic/data/services/database/database.steps.dart';
import 'package:crossonic/data/services/database/log_interceptor.dart';
import 'package:crossonic/data/services/database/migration_error.dart';
import 'package:crossonic/data/services/database/tables/collection_download.dart';
import 'package:crossonic/data/services/database/tables/cover_cache.dart';
import 'package:crossonic/data/services/database/tables/download_task.dart';
import 'package:crossonic/data/services/database/tables/favorites_table.dart';
import 'package:crossonic/data/services/database/tables/folder_provenance.dart';
import 'package:crossonic/data/services/database/tables/home_snapshot.dart';
import 'package:crossonic/data/services/database/tables/key_value.dart';
import 'package:crossonic/data/services/database/tables/local_album_aggregate.dart';
import 'package:crossonic/data/services/database/tables/local_artist_aggregate.dart';
import 'package:crossonic/data/services/database/tables/local_genre_aggregate.dart';
import 'package:crossonic/data/services/database/tables/local_scan_directory.dart';
import 'package:crossonic/data/services/database/tables/local_scan_state.dart';
import 'package:crossonic/data/services/database/tables/local_songs.dart';
import 'package:crossonic/data/services/database/tables/log_message.dart';
import 'package:crossonic/data/services/database/tables/playlist.dart';
import 'package:crossonic/data/services/database/tables/playlist_song.dart';
import 'package:crossonic/data/services/database/tables/priority_queue.dart';
import 'package:crossonic/data/services/database/tables/queue.dart';
import 'package:crossonic/data/services/database/tables/queue_song.dart';
import 'package:crossonic/data/services/database/tables/scrobble.dart';
import 'package:crossonic/data/services/database/tables/song_download.dart';
import 'package:crossonic/data/services/database/tables/song_links.dart';
import 'package:crossonic/data/services/database/tables/song_table.dart';
import 'package:crossonic/data/services/database/tables/sync_album_covers.dart';
import 'package:drift/drift.dart';
import 'package:drift/extensions/json1.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    KeyValueTable,
    ScrobbleTable,
    PlaylistTable,
    PlaylistSongTable,
    DownloadTask,
    FavoritesTable,
    LogMessageTable,
    CoverCacheTable,
    SongTable,
    QueueTable,
    QueueSongTable,
    PriorityQueueSongTable,
    SongDownloadTable,
    CollectionDownloadTable,
    LocalSongsTable,
    SongLinksTable,
    SyncAlbumCoversTable,
    LocalArtistAggregateTable,
    LocalAlbumAggregateTable,
    LocalGenreAggregateTable,
    HomeSnapshotTable,
    LocalScanStateTable,
    LocalScanDirectoryTable,
    FolderProvenanceTable,
  ],
  include: {'views.drift'},
)
class Database extends _$Database {
  /// The file (native) / storage entry (web) name of the app database. The
  /// recovery quarantine and the open connection both derive from it.
  static const String databaseName = 'crossonic_database';

  Database([QueryExecutor? e]) : super(e ?? _openConnection());

  @override
  int get schemaVersion => 22;

  Future<void> clearAll() async {
    await customStatement("PRAGMA foreign_keys = OFF");
    try {
      await transaction(() async {
        for (var table in allTables) {
          if (table == keyValueTable) {
            await managers.keyValueTable
                .filter(
                  (f) => f.key(AppImageRepository.integrationDisabledKey).not(),
                )
                .delete();
            continue;
          }
          await delete(table).go();
        }
      });
    } finally {
      await customStatement("PRAGMA foreign_keys = ON");
    }
  }

  /// Deletes cached rows scoped to [serverId] (`<serverId>:...`) without
  /// touching other servers' data or key-value state. Local library tables
  /// keep their rows and files, but the server facet of the cache is dropped
  /// with it: `song_links` rows of [serverId] are deleted and the
  /// `local_songs.serverSongId` of its songs is nulled, so every file the
  /// server owned becomes a custom user file instead of a ghost server item.
  Future<void> clearServerData(String serverId) async {
    final prefix = "$serverId:";
    final upper = "$serverId;";
    Expression<bool> scoped(Column<String> col) =>
        col.isBiggerOrEqualValue(prefix) & col.isSmallerThanValue(upper);

    await transaction(() async {
      await (delete(
        playlistSongTable,
      )..where((t) => scoped(t.songId) | scoped(t.playlistId))).go();
      await (delete(playlistTable)..where((t) => scoped(t.id))).go();
      await (delete(queueSongTable)..where((t) => scoped(t.songId))).go();
      await (delete(
        priorityQueueSongTable,
      )..where((t) => scoped(t.songId))).go();
      await (delete(favoritesTable)..where((t) => scoped(t.id))).go();
      await (delete(scrobbleTable)..where((t) => scoped(t.songId))).go();
      await (delete(songDownloadTable)..where((t) => scoped(t.songId))).go();
      await (delete(collectionDownloadTable)..where((t) => scoped(t.id))).go();
      await (delete(coverCacheTable)..where((t) => scoped(t.coverId))).go();
      await (delete(songTable)..where((t) => scoped(t.id))).go();
      // demote the cache: the files stay, the server attribution goes
      await (delete(
        songLinksTable,
      )..where((t) => t.serverConfigId.equals(serverId))).go();
      await (update(localSongsTable)..where((t) => scoped(t.serverSongId)))
          .write(const LocalSongsTableCompanion(serverSongId: Value(null)));
      await (delete(
        folderProvenanceTable,
      )..where((t) => t.serverConfigId.equals(serverId))).go();
    });
  }

  /// Demotes every cached file of [serverId] to a custom user file: deletes
  /// the server's `song_links` rows, nulls `local_songs.serverSongId` of its
  /// songs and drops the folder provenance binding. The files themselves are
  /// never touched — they stay playable as custom songs. Used when the sync
  /// server changes and the user chose to keep the existing cache.
  Future<void> demoteServerCache(String serverId) async {
    final prefix = "$serverId:";
    final upper = "$serverId;";
    Expression<bool> scoped(Column<String> col) =>
        col.isBiggerOrEqualValue(prefix) & col.isSmallerThanValue(upper);

    await transaction(() async {
      await (delete(
        songLinksTable,
      )..where((t) => t.serverConfigId.equals(serverId))).go();
      await (update(localSongsTable)..where((t) => scoped(t.serverSongId)))
          .write(const LocalSongsTableCompanion(serverSongId: Value(null)));
      await (delete(
        folderProvenanceTable,
      )..where((t) => t.serverConfigId.equals(serverId))).go();
    });
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      await customStatement("PRAGMA foreign_keys = OFF");
      try {
        Log.info("Migrating database from schema version $from to $to");
        await transaction(
          () async => m.runMigrationSteps(
            from: from,
            to: to,
            steps: migrationSteps(
              from1To2: (m, schema) async {
                await m.createTable(schema.scrobble);
              },
              from2To3: (m, schema) async {
                await m.createTable(schema.playlist);
                await m.createTable(schema.playlistSong);
              },
              from3To4: (m, schema) async {
                await m.createTable(schema.downloadTask);
              },
              from4To5: (m, schema) async {
                await m.createTable(schema.favorites);
              },
              from5To6: (m, schema) async {
                await m.createTable(schema.logMessage);
              },
              from6To7: (m, schema) async {
                await m.createTable(schema.coverCache);
                await m.alterTable(
                  TableMigration(
                    schema.playlistSong,
                    columnTransformer: {
                      schema.playlistSong.coverId: schema
                          .playlistSong
                          .childModelJson
                          .jsonExtract("\$.coverArt"),
                    },
                  ),
                );
              },
              from7To8: (m, schema) async {
                await m.createTable(schema.song);
                await m.deleteTable(schema.playlistSong.actualTableName);
                await m.createTable(schema.playlistSong);
              },
              from8To9: (m, schema) async {
                await m.createTable(schema.queue);
                await m.createTable(schema.queueSong);
                await m.createTable(schema.priorityQueue);
                await m.createIndex(playlistSongIndex);
                await m.createIndex(queueSongIndex);
                await m.createIndex(prioQueueSongIndex);
              },
              from9To10: (m, schema) async {
                await m.addColumn(schema.song, schema.song.contentType);
                await m.addColumn(schema.song, schema.song.sampleRate);
                await m.addColumn(schema.song, schema.song.bitDepth);
                await m.addColumn(schema.song, schema.song.bitRate);
              },
              from10To11: (m, schema) async {
                // These indexes were missing originally in from8To9. Add them here
                // for users who already ran the incomplete migration.
                await customStatement(
                  'CREATE INDEX IF NOT EXISTS queue_song_index ON queue_song ("index" ASC)',
                );
                await customStatement(
                  'CREATE INDEX IF NOT EXISTS prio_queue_song_index ON priority_queue ("index" ASC)',
                );
              },
              from11To12: (m, schema) async {
                await m.createIndex(logMessageSessionIndex);
              },
              from12To13: (m, schema) async {
                await m.createTable(schema.songDownload);
              },
              from13To14: (m, schema) async {
                await m.createTable(schema.collectionDownload);
              },
              from14To15: (m, schema) async {
                await m.createTable(schema.localSongs);
                await m.createIndex(schema.localSongsPath);
                await m.createIndex(schema.localSongsAlbum);
                await m.createIndex(schema.localSongsArtist);
                await m.createView(schema.localAlbums);
                await m.createView(schema.localArtists);
              },
              from15To16: (m, schema) async {
                await m.addColumn(
                  schema.localSongs,
                  schema.localSongs.serverSongId,
                );
                await m.createIndex(schema.localSongsServerSong);
              },
              from16To17: (m, schema) async {
                await m.addColumn(
                  schema.localSongs,
                  schema.localSongs.matchKey,
                );
                await m.createIndex(schema.localSongsMatchKey);
                await m.createTable(schema.songLinks);
                await m.createIndex(schema.songLinksServerSong);
                await m.createIndex(schema.songLinksLocal);
              },
              from17To18: (m, schema) async {
                // Cover bytes move into the table on web, where the table is the
                // persistent store. Native keeps bytes in cache files and the
                // column stays null.
                await m.addColumn(schema.coverCache, schema.coverCache.bytes);
              },
              from18To19: (m, schema) async {
                // Folder art: one cover.jpg per managed album directory, with the
                // ownership record that lets a rewrite tell app art from user art.
                await m.createTable(schema.syncAlbumCovers);
              },
              from19To20: (m, schema) async {
                // Cached read layer: everything the app currently recomputes on
                // every read (artist/album/genre aggregates, home section
                // snapshots, folder scan state) gets its storage here, in one
                // migration, so the writer cards never bump the schema in
                // parallel. Nothing reads or writes these tables yet.
                await m.createTable(schema.localArtistAggregate);
                await m.createIndex(schema.localArtistAggregateSort);
                await m.createTable(schema.localAlbumAggregate);
                await m.createIndex(schema.localAlbumAggregateRecent);
                await m.createIndex(schema.localAlbumAggregateName);
                await m.createIndex(schema.localAlbumAggregateArtist);
                await m.createIndex(schema.localAlbumAggregateYear);
                await m.createIndex(schema.localAlbumAggregatePlayCount);
                await m.createTable(schema.localGenreAggregate);
                await m.createTable(schema.homeSnapshot);
                await m.createTable(schema.localScanState);
                await m.createTable(schema.localScanDirectory);
                // Monotonic local-index generation counter: the scanner bumps
                // it on every scan that changed any row, and a home snapshot's
                // source_signature reads it, so invalidation is one integer
                // comparison. Seeded here so the row exists from the migration.
                await customStatement(
                  'INSERT OR IGNORE INTO key_value ("key", "value") '
                  "VALUES ('local_index_generation', '0')",
                );
                // The local_albums/local_artists view SQL changed after the
                // schema-19 snapshot was dumped (cover_id fallback + json_each
                // artist expansion), so databases that migrated through 19
                // still carry the old definitions while fresh installs get the
                // new ones. Recreate both views so every path converges on the
                // current definitions recorded in the schema-20 snapshot.
                await customStatement('DROP VIEW IF EXISTS local_albums');
                await customStatement('DROP VIEW IF EXISTS local_artists');
                await m.createView(schema.localAlbums);
                await m.createView(schema.localArtists);
              },
              from20To21: (m, schema) async {
                // Read-path card (t_44959eab): the aggregates become
                // self-sufficient for the read paths. The album rollup
                // carries the AlbumID3Model fields the Dart regrouping used
                // to compute per call (oldest scannedAt, summed per-track
                // rounded duration, top genre, star date, artist sort key)
                // plus an index serving the per-artist album join, and the
                // artist rollup carries the star date. Existing rollup rows
                // keep NULLs in the new columns until the next rebuild; the
                // service bootstraps that on its first read.
                await m.addColumn(
                  schema.localAlbumAggregate,
                  schema.localAlbumAggregate.normalisedAlbumArtist,
                );
                await m.addColumn(
                  schema.localAlbumAggregate,
                  schema.localAlbumAggregate.durationSeconds,
                );
                await m.addColumn(
                  schema.localAlbumAggregate,
                  schema.localAlbumAggregate.oldestAddedAt,
                );
                await m.addColumn(
                  schema.localAlbumAggregate,
                  schema.localAlbumAggregate.topGenre,
                );
                await m.addColumn(
                  schema.localAlbumAggregate,
                  schema.localAlbumAggregate.starredAt,
                );
                await m.addColumn(
                  schema.localArtistAggregate,
                  schema.localArtistAggregate.starredAt,
                );
                await m.createIndex(schema.localAlbumAggregateArtistId);
                // The S1 maintenance card annotated local_songs_genre on
                // local_songs but deliberately did not bump the version or add
                // a migration step (schemaVersion stayed 20), so databases
                // that reached v20 never picked the index up. The v21 snapshot
                // carries it, so create it here for everything upgrading.
                await m.createIndex(schema.localSongsGenre);
              },
              from21To22: (m, schema) async {
                // Import provenance: which server a sync folder belongs to, so
                // a re-sync matches the files already in the folder instead of
                // downloading everything from scratch.
                await m.createTable(schema.folderProvenance);
                await m.createIndex(schema.folderProvenanceServer);
              },
            ),
          ),
        );

        if (kDebugMode) {
          // Fail if the migration broke foreign keys
          final wrongForeignKeys = await customSelect(
            'PRAGMA foreign_key_check',
          ).get();
          assert(
            wrongForeignKeys.isEmpty,
            '${wrongForeignKeys.map((e) => e.data)}',
          );
        }
      } catch (e, st) {
        // Surface any failure of the upgrade chain as a typed error carrying
        // the version range and the underlying cause. Without this, a stored
        // database the chain cannot migrate (an uncovered old schema, a
        // future version after an app downgrade, or a step that throws inside
        // drift — e.g. the uncaught "Bad state: No element") escapes as a raw
        // exception. The open path classifies DatabaseMigrationError and
        // decides between retry, quarantine and rebuild (Mai's policy: try to
        // migrate, rebuild when impossible, never hang).
        throw DatabaseMigrationError(
          fromVersion: from,
          toVersion: to,
          cause: e,
          causeStackTrace: st,
        );
      } finally {
        await customStatement("PRAGMA foreign_keys = ON");
      }
    },
    beforeOpen: (details) async {
      await customStatement("PRAGMA foreign_keys = ON");
      await customStatement("PRAGMA journal_mode = WAL");
      await customStatement("PRAGMA busy_timeout = 5000");
    },
  );

  static QueryExecutor _openConnection() {
    final db = driftDatabase(
      name: databaseName,
      native: const DriftNativeOptions(
        databaseDirectory: getApplicationSupportDirectory,
      ),
      web: DriftWebOptions(
        sqlite3Wasm: Uri.parse("sqlite3.wasm"),
        driftWorker: Uri.parse("drift_worker.js"),
      ),
    ).interceptWith(LogInterceptor());
    return db;
  }
}
