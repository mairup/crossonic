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
import 'package:crossonic/data/services/database/tables/key_value.dart';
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
  ],
  include: {'views.drift'},
)
class Database extends _$Database {
  /// The file (native) / storage entry (web) name of the app database. The
  /// recovery quarantine and the open connection both derive from it.
  static const String databaseName = 'crossonic_database';

  Database([QueryExecutor? e]) : super(e ?? _openConnection());

  @override
  int get schemaVersion => 23;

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
  /// touching local library tables (`local_songs`, `song_links`), other
  /// servers' data, or key-value state.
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
                await m.createTable(schema.syncAlbumCovers);
              },
              from19To20: (m, schema) async {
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
                await customStatement('DROP VIEW IF EXISTS local_albums');
                await customStatement('DROP VIEW IF EXISTS local_artists');
                await m.createView(schema.localAlbums);
                await m.createView(schema.localArtists);
              },
              from20To21: (m, schema) async {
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
                await m.createIndex(schema.localSongsGenre);
              },
              from21To22: (m, schema) async {
                await m.createTable(schema.folderProvenance);
                await m.createIndex(schema.folderProvenanceServer);
              },
              from22To23: (m, schema) async {
                // Drop obsolete folder-sync, aggregate, snapshot, and
                // provenance tables now replaced by the private hidden hash
                // sync store and dedicated Local tab.
                await customStatement('DROP TABLE IF EXISTS sync_album_covers');
                await customStatement(
                  'DROP TABLE IF EXISTS local_artist_aggregate',
                );
                await customStatement(
                  'DROP TABLE IF EXISTS local_album_aggregate',
                );
                await customStatement(
                  'DROP TABLE IF EXISTS local_genre_aggregate',
                );
                await customStatement('DROP TABLE IF EXISTS home_snapshot');
                await customStatement('DROP TABLE IF EXISTS local_scan_state');
                await customStatement(
                  'DROP TABLE IF EXISTS local_scan_directory',
                );
                await customStatement('DROP TABLE IF EXISTS folder_provenance');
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
