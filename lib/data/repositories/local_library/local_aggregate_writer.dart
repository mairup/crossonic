/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';

/// Keeps the S1 aggregate tables (`local_artist_aggregate`,
/// `local_album_aggregate`, `local_genre_aggregate`) in step with
/// `local_songs`, so a read path can answer from the rollups instead of
/// re-grouping the whole index on every call.
///
/// The rollups are *derived* state: [rebuild] recomputes all three tables
/// from the indexed rows plus the favorites table, and every library mutation
/// (scan completion, folder clear, star/unstar, a sync metadata write, a row
/// delete) funnels through this writer so the tables never drift from a
/// from-scratch recompute. The grouping rules mirror
/// `LocalSubsonicService`'s read paths one-for-one — see the per-helper notes.
class LocalAggregateWriter {
  LocalAggregateWriter({required this.database});

  final db.Database database;

  /// Keyvalue marker recording the schema version the aggregates were last
  /// rebuilt at. The service's read paths rebuild once when it is missing or
  /// stale (a database upgraded onto the aggregate columns, or one whose
  /// rollups predate them), so an upgrade never serves empty or NULL rollups.
  static const aggregatesVersionKey = 'local_aggregates_version';

  /// Recomputes every aggregate row from the current `local_songs` index and
  /// the favorites table, replacing the three aggregate tables wholesale.
  ///
  /// This is the reference computation: after any mutation the tables must
  /// equal what [rebuild] would produce, so the mutation paths either call it
  /// directly (structural changes) or apply a targeted update that is
  /// recompute-equivalent (star/unstar only flips `local_album_aggregate
  /// .starred`).
  Future<void> rebuild() async {
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.state.equals('indexed'))).get();
    final starredAlbums = await _starredFavorites('album');
    final starredArtists = await _starredFavorites('artist');

    final albumGroups = _albumRows(rows);
    final albumsByArtist = _albumsByArtistId(albumGroups);

    final albumCompanions = <db.LocalAlbumAggregateTableCompanion>[
      for (final entry in albumGroups.entries)
        _albumCompanion(entry.key, entry.value, starredAlbums),
    ];

    // One row per credited artist (the same set getArtists lists): every name
    // in `artist`, the `artists` list and `albumArtist` of an indexed row.
    final artistNames = _artistNamesById(rows);
    // songCount / durationMs / newestAddedAt roll up every song the artist is
    // credited on (always at least one, so newestAddedAt is defined);
    // albumCount is the count of albums the artist *owns* (is the album
    // artist of), which is what the service's getArtists reports.
    final credited = _creditedSongsByArtistId(rows);
    final artistCompanions = <db.LocalArtistAggregateTableCompanion>[
      for (final entry in artistNames.entries)
        _artistCompanion(
          entry.key,
          entry.value,
          albumsByArtist[entry.key]?.length ?? 0,
          credited[entry.key] ?? const [],
          starredArtists[entry.key],
        ),
    ];

    final genreCompanions = _genreCompanions(rows);

    await database.transaction(() async {
      await database.batch((batch) {
        batch.deleteAll(database.localArtistAggregateTable);
        batch.deleteAll(database.localAlbumAggregateTable);
        batch.deleteAll(database.localGenreAggregateTable);
        batch.insertAll(database.localAlbumAggregateTable, albumCompanions);
        batch.insertAll(database.localArtistAggregateTable, artistCompanions);
        batch.insertAll(database.localGenreAggregateTable, genreCompanions);
      });
      // Stamp the marker in the same transaction: the rollups and the record
      // that they are current commit (or roll back) together.
      await database.into(database.keyValueTable).insert(
        db.KeyValueTableCompanion.insert(
          key: aggregatesVersionKey,
          value: jsonEncode(database.schemaVersion.toString()),
        ),
        mode: InsertMode.replace,
      );
    });
  }

  /// Empties the three aggregate tables. The folder-clear path calls this
  /// after deleting the indexed rows, so the rollups go with the songs rather
  /// than outliving them.
  Future<void> clear() async {
    await database.batch((batch) {
      batch.deleteAll(database.localArtistAggregateTable);
      batch.deleteAll(database.localAlbumAggregateTable);
      batch.deleteAll(database.localGenreAggregateTable);
    });
  }

  /// Flips the star state of [albumIds] in `local_album_aggregate` — the
  /// only aggregate field a star carries: the `starred` boolean and its
  /// `starredAt` date projection. [albumIds] may be raw or server-scoped;
  /// the raw part is what the rollup keys on. [at] is the favorites row's
  /// date and must be passed when starring (the service stars with the same
  /// instant it writes to `favorites`). Song and artist stars have no album
  /// aggregate column and so never reach here.
  Future<void> setAlbumStarred(
    Iterable<String> albumIds, {
    required bool starred,
    DateTime? at,
  }) async {
    final ids = albumIds.map(scopeRawId).toSet();
    if (ids.isEmpty) return;
    await (database.update(
      database.localAlbumAggregateTable,
    )..where((t) => t.albumId.isIn(ids.toList()))).write(
      db.LocalAlbumAggregateTableCompanion(
        starred: Value(starred),
        starredAt: Value(starred ? at : null),
      ),
    );
  }

  /// Flips the star state of [artistIds] in `local_artist_aggregate`
  /// (`starredAt`), the artist-side counterpart of [setAlbumStarred].
  /// [at] is the favorites row's date and must be passed when starring.
  Future<void> setArtistStarred(
    Iterable<String> artistIds, {
    required bool starred,
    DateTime? at,
  }) async {
    final ids = artistIds.map(scopeRawId).toSet();
    if (ids.isEmpty) return;
    await (database.update(
      database.localArtistAggregateTable,
    )..where((t) => t.artistId.isIn(ids.toList()))).write(
      db.LocalArtistAggregateTableCompanion(
        starredAt: Value(starred ? at : null),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Grouping — mirrors LocalSubsonicService's read-path helpers.
  // ---------------------------------------------------------------------------

  /// `albumArtist ?? artist ?? ""`, exactly as the service's `_albumArtistOf`.
  String _albumArtistOf(db.LocalSongsTableData row) =>
      row.albumArtist ?? row.artist ?? '';

  /// Albums keyed by `localAlbumId(album, albumArtistOf(row))`, skipping rows
  /// without an album — the service's `_albumRows`.
  Map<String, List<db.LocalSongsTableData>> _albumRows(
    Iterable<db.LocalSongsTableData> rows,
  ) {
    final groups = <String, List<db.LocalSongsTableData>>{};
    for (final row in rows) {
      final album = row.album;
      if (album == null) continue;
      groups
          .putIfAbsent(
            localAlbumId(album, _albumArtistOf(row)),
            () => [],
          )
          .add(row);
    }
    return groups;
  }

  /// Albums grouped by the artist id of their album artist, skipping albums
  /// with no album artist — the service's `_albumsByArtistId`.
  Map<String, List<MapEntry<String, List<db.LocalSongsTableData>>>>
  _albumsByArtistId(Map<String, List<db.LocalSongsTableData>> albums) {
    final grouped =
        <String, List<MapEntry<String, List<db.LocalSongsTableData>>>>{};
    for (final entry in albums.entries) {
      final albumArtist = _albumArtistOf(entry.value.first);
      if (albumArtist.isEmpty) continue;
      grouped.putIfAbsent(localArtistId(albumArtist), () => []).add(entry);
    }
    return grouped;
  }

  /// Artist id -> display name for every credited artist, first occurrence
  /// winning — the service's `_artistNamesById` (artist, artists list,
  /// albumArtist).
  Map<String, String> _artistNamesById(
    Iterable<db.LocalSongsTableData> rows,
  ) {
    final byId = <String, String>{};
    void add(String? name) {
      if (name == null || name.isEmpty) return;
      byId.putIfAbsent(localArtistId(name), () => name);
    }

    for (final row in rows) {
      add(row.artist);
      for (final name in row.artists) {
        add(name);
      }
      add(row.albumArtist);
    }
    return byId;
  }

  /// Artist id -> the distinct indexed rows that credit them (any of `artist`,
  /// the `artists` list, `albumArtist`), for the song/duration recency rollup.
  /// A row is credited to an artist at most once even when the name shows up in
  /// several of those fields, so songCount counts songs, not credits.
  Map<String, List<db.LocalSongsTableData>> _creditedSongsByArtistId(
    Iterable<db.LocalSongsTableData> rows,
  ) {
    final credited = <String, List<db.LocalSongsTableData>>{};
    final seen = <String, Set<String>>{};
    void add(String? name, db.LocalSongsTableData row) {
      if (name == null || name.isEmpty) return;
      final id = localArtistId(name);
      if (!seen.putIfAbsent(id, () => <String>{}).add(row.uuid)) return;
      credited.putIfAbsent(id, () => []).add(row);
    }

    for (final row in rows) {
      add(row.artist, row);
      for (final name in row.artists) {
        add(name, row);
      }
      add(row.albumArtist, row);
    }
    return credited;
  }

  db.LocalAlbumAggregateTableCompanion _albumCompanion(
    String albumId,
    List<db.LocalSongsTableData> rows,
    Map<String, DateTime> starredAlbums,
  ) {
    final first = rows.first;
    final album = first.album ?? '';
    final albumArtist = _albumArtistOf(first);
    return db.LocalAlbumAggregateTableCompanion.insert(
      albumId: albumId,
      name: album,
      normalisedName: normalize(album),
      albumArtistName: albumArtist,
      albumArtistId: Value(
        albumArtist.isEmpty ? null : localArtistId(albumArtist),
      ),
      // The model-ready projections the read paths used to compute per call:
      // the artist sort key, the summed per-track rounded duration (the
      // service's album duration is Σ (durationMs + 500) ~/ 1000, null rows
      // contributing 0), the oldest scannedAt (`created`), the most common
      // genre, and the star date.
      normalisedAlbumArtist: Value(normalize(albumArtist)),
      durationSeconds: Value(
        rows.fold<int>(
          0,
          (sum, row) =>
              sum + (row.durationMs == null ? 0 : (row.durationMs! + 500) ~/ 1000),
        ),
      ),
      oldestAddedAt: Value(
        rows.map((row) => row.scannedAt).reduce((a, b) => a.isBefore(b) ? a : b),
      ),
      topGenre: Value(_mostCommonGenre(rows)),
      year: Value(_albumYear(rows)),
      songCount: Value(rows.length),
      durationMs: Value(rows.fold(0, (sum, row) => sum + (row.durationMs ?? 0))),
      coverId: Value(_coverSource(rows)),
      newestAddedAt: rows
          .map((row) => row.scannedAt)
          .reduce((a, b) => a.isAfter(b) ? a : b),
      // The local source carries no play counts; the column stays 0 until a
      // source that does is wired in.
      playCount: const Value(0),
      starred: Value(starredAlbums.containsKey(albumId)),
      starredAt: Value(starredAlbums[albumId]),
    );
  }

  db.LocalArtistAggregateTableCompanion _artistCompanion(
    String artistId,
    String name,
    int albumCount,
    List<db.LocalSongsTableData> songs,
    DateTime? starredAt,
  ) {
    return db.LocalArtistAggregateTableCompanion.insert(
      artistId: artistId,
      name: name,
      indexKey: _indexKey(name),
      albumCount: Value(albumCount),
      songCount: Value(songs.length),
      durationMs: Value(songs.fold(0, (sum, row) => sum + (row.durationMs ?? 0))),
      newestAddedAt: songs.isEmpty
          ? DateTime.fromMillisecondsSinceEpoch(0)
          : songs
                .map((row) => row.scannedAt)
                .reduce((a, b) => a.isAfter(b) ? a : b),
      starredAt: Value(starredAt),
    );
  }

  /// Per-genre song/album counts, keyed by the raw genre string — the
  /// service's `getGenres` (null/empty genres skipped, albums counted by
  /// `localAlbumId` among the genre's rows that carry an album).
  List<db.LocalGenreAggregateTableCompanion> _genreCompanions(
    Iterable<db.LocalSongsTableData> rows,
  ) {
    final songCounts = <String, int>{};
    final albumKeys = <String, Set<String>>{};
    for (final row in rows) {
      final genre = row.genre;
      if (genre == null || genre.isEmpty) continue;
      songCounts.update(genre, (value) => value + 1, ifAbsent: () => 1);
      final album = row.album;
      if (album != null) {
        albumKeys
            .putIfAbsent(genre, () => <String>{})
            .add(localAlbumId(album, _albumArtistOf(row)));
      }
    }
    return [
      for (final entry in songCounts.entries)
        db.LocalGenreAggregateTableCompanion.insert(
          genre: entry.key,
          songCount: Value(entry.value),
          albumCount: Value(albumKeys[entry.key]?.length ?? 0),
        ),
    ];
  }

  // ---------------------------------------------------------------------------
  // Scalar helpers — identical to the service's private counterparts.
  // ---------------------------------------------------------------------------

  /// First row that carries a cover: its `coverId` when set, else its uuid —
  /// the service's `_coverSource`.
  String? _coverSource(Iterable<db.LocalSongsTableData> rows) {
    String? fallback;
    for (final row in rows) {
      if (!row.hasCover) continue;
      if (row.coverId != null) return row.coverId;
      fallback ??= row.uuid;
    }
    return fallback;
  }

  /// Smallest positive year among the rows, null when none carries one — the
  /// service's `_albumYear`.
  int? _albumYear(Iterable<db.LocalSongsTableData> rows) {
    int? year;
    for (final row in rows) {
      final value = row.year;
      if (value == null || value <= 0) continue;
      if (year == null || value < year) year = value;
    }
    return year;
  }

  /// Normalised initial letter for index browsing — the service's `_indexKey`.
  String _indexKey(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '#';
    final first = trimmed.substring(0, 1).toUpperCase();
    return RegExp(r'[A-Z]').hasMatch(first) ? first : '#';
  }

  /// Most frequent non-empty genre among the rows, first-encountered winning
  /// ties — the service's `_mostCommonGenre` (the album rollup's `topGenre`).
  String? _mostCommonGenre(Iterable<db.LocalSongsTableData> rows) {
    final counts = <String, int>{};
    for (final row in rows) {
      final genre = row.genre;
      if (genre == null || genre.isEmpty) continue;
      counts.update(genre, (value) => value + 1, ifAbsent: () => 1);
    }
    String? best;
    var bestCount = 0;
    for (final entry in counts.entries) {
      if (entry.value > bestCount) {
        best = entry.key;
        bestCount = entry.value;
      }
    }
    return best;
  }

  /// Raw ids present in the favorites table of [type] (`album` / `artist`)
  /// mapped to their star date — the service's `_favoritesOfType`, restricted
  /// to the `local:` scope the rollups key on.
  Future<Map<String, DateTime>> _starredFavorites(String type) async {
    final rows = await (database.select(
      database.favoritesTable,
    )..where((t) => t.type.equals(type))).get();
    return {
      for (final row in rows)
        if (row.id.startsWith('local:')) scopeRawId(row.id): row.starred,
    };
  }
}