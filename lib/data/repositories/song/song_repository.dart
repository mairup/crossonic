/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/linking/song_link_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/helpers.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/converters/artist_ref_list_converter.dart';
import 'package:crossonic/data/services/database/converters/date_converter.dart'
    as dbdate;
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/opensubsonic/models/child_model.dart';
import 'package:drift/drift.dart';

class SongRepository {
  final Database _db;
  final FavoritesRepository _favorites;
  final SongLinkRepository? _linksOverride;
  late final SongLinkRepository _links =
      _linksOverride ?? SongLinkRepository(database: _db);

  SongRepository({
    required this._db,
    required this._favorites,
    SongLinkRepository? links,
  }) : _linksOverride = links;

  Song songFromDBModel(SongTableData model) => songFromDbRow(model);

  Future<Song> songFromChildModel(ChildModel child, {String? serverId}) async {
    final song = _songFromChildModel(child, serverId);
    await _storeSongsInDB([song]);
    _updateSongFavorites([(id: song.id, starred: child.starred)]);
    await _linkAdded([child], serverId);
    return song;
  }

  Future<Iterable<Song>> songsFromChildModels(
    Iterable<ChildModel> children, {
    String? serverId,
  }) async {
    if (children.isEmpty) return [];

    final songs = children.map((c) => _songFromChildModel(c, serverId));
    await _storeSongsInDB(songs);
    _updateSongFavorites(
      children.map((c) => (id: _scoped(c.id, serverId), starred: c.starred)),
    );
    await _linkAdded(children, serverId);
    return songs;
  }

  /// Links newly stored server songs to local files. The local surface
  /// (serverId null, ids `local:`) never links, and neither does the local
  /// server, so a file is never linked to itself.
  Future<void> _linkAdded(
    Iterable<ChildModel> children,
    String? serverId,
  ) async {
    if (serverId == null || serverId == AuthRepository.localServerId) return;
    await _links.onServerSongsAdded(children.toList(), serverId);
  }

  String _scoped(String id, String? serverId) =>
      serverId == null ? id : scopeId(serverId, id);

  /// The favorite songs the local library can render on its own: every
  /// `favorites` row of type song joined with its `song_table` metadata.
  /// Asked for when the server is unreachable, so nothing here touches it.
  /// Ordered by the starred date, which is the order the server's favorites
  /// list arrives in.
  Future<List<Song>> localFavoriteSongs() async {
    return (await (_db.select(_db.songTable).join([
              innerJoin(
                _db.favoritesTable,
                _db.favoritesTable.id.equalsExp(_db.songTable.id) &
                    _db.favoritesTable.type.equals(FavoriteType.song.name),
              ),
            ])..orderBy([OrderingTerm.desc(_db.favoritesTable.starred)]))
            .map((row) => songFromDBModel(row.readTable(_db.songTable)))
            .get())
        .toList();
  }

  void _updateSongFavorites(Iterable<({String id, DateTime? starred})>? songs) {
    _favorites.updateAll(
      (songs ?? []).map(
        (s) => (type: FavoriteType.song, id: s.id, starred: s.starred),
      ),
    );
  }

  Future<void> _storeSongsInDB(Iterable<Song> songs) async {
    await _db.managers.songTable.bulkCreate(
      (o) => songs.map(
        (s) => o(
          id: s.id,
          title: s.title,
          coverId: s.coverId,
          displayArtist: s.displayArtist,
          albumName: Value(s.album?.name),
          albumId: Value(s.album?.id),
          updated: DateTime.now(),
          durationMs: Value(s.duration?.inMilliseconds),
          artists: Value(
            s.artists.map((a) => ArtistRef(id: a.id, name: a.name)).toList(),
          ),
          genres: Value(s.genres.toList()),
          bpm: Value(s.bpm),
          trackNr: Value(s.trackNr),
          discNr: Value(s.discNr),
          trackGain: Value(s.trackGain),
          albumGain: Value(s.albumGain),
          fallbackGain: Value(s.fallbackGain),
          originalDate: Value(
            s.originalDate != null
                ? dbdate.Date(
                    year: s.originalDate!.year,
                    month: s.originalDate!.month,
                    day: s.originalDate!.day,
                  )
                : null,
          ),
          releaseDate: Value(
            s.releaseDate != null
                ? dbdate.Date(
                    year: s.releaseDate!.year,
                    month: s.releaseDate!.month,
                    day: s.releaseDate!.day,
                  )
                : null,
          ),
          contentType: Value(s.contentType),
          sampleRate: Value(s.sampleRate),
          bitRate: Value(s.bitRate),
          bitDepth: Value(s.bitDepth),
        ),
      ),
      onConflict: DoUpdate.withExcluded(
        (old, excluded) => SongTableCompanion.custom(
          title: excluded.title,
          releaseDate: excluded.releaseDate,
          originalDate: excluded.originalDate,
          fallbackGain: excluded.fallbackGain,
          albumGain: excluded.albumGain,
          trackGain: excluded.trackGain,
          discNr: excluded.discNr,
          trackNr: excluded.trackNr,
          bpm: excluded.bpm,
          genres: excluded.genres,
          artists: excluded.artists,
          displayArtist: excluded.displayArtist,
          coverId: excluded.coverId,
          durationMs: excluded.durationMs,
          albumId: excluded.albumId,
          albumName: excluded.albumName,
          updated: excluded.updated,
          contentType: excluded.contentType,
          sampleRate: excluded.sampleRate,
          bitRate: excluded.bitRate,
          bitDepth: excluded.bitDepth,
        ),
      ),
    );
  }

  Song _songFromChildModel(ChildModel child, String? serverId) {
    String scoped(String id) => serverId == null ? id : scopeId(serverId, id);

    Date? originalDate;
    if (child.originalReleaseDate != null &&
        child.originalReleaseDate!.year != null) {
      originalDate = Date.fromItemDateModel(child.originalReleaseDate!);
    } else if (child.year != null) {
      originalDate = Date(year: child.year!, month: null, day: null);
    }

    Date? releaseDate;
    if (child.releaseDate != null && child.releaseDate!.year != null) {
      releaseDate = Date.fromItemDateModel(child.releaseDate!);
    } else if (child.year != null) {
      releaseDate = Date(year: child.year!, month: null, day: null);
    }

    if (releaseDate != null) {
      if (originalDate != null) {
        if (originalDate > releaseDate) {
          releaseDate = originalDate;
        }
      } else {
        originalDate = releaseDate;
      }
    }

    return Song(
      id: scoped(child.id),
      coverId: scoped(child.coverArt ?? child.id),
      title: child.title,
      displayArtist:
          emptyToNull(child.displayArtist) ??
          child.artists?.map((a) => a.name).join(", ") ??
          child.artist ??
          child.displayAlbumArtist ??
          child.albumArtists?.map((a) => a.name).join(", ") ??
          "Unknown artist",
      artists:
          (child.artists ?? child.albumArtists)
              ?.map((a) => (id: scoped(a.id), name: a.name))
              .toList() ??
          (emptyToNull(child.artistId) != null &&
                  emptyToNull(child.artist) != null
              ? [(id: scoped(child.artistId!), name: child.artist!)]
              : []),
      album:
          emptyToNull(child.albumId) != null && emptyToNull(child.album) != null
          ? (id: scoped(child.albumId!), name: child.album!)
          : null,
      genres: child.genres != null
          ? child.genres!.map((g) => g.name)
          : (child.genre != null && child.genre!.isNotEmpty
                ? [child.genre!]
                : []),
      duration: child.duration != null
          ? Duration(seconds: child.duration!)
          : null,
      releaseDate: releaseDate,
      originalDate: originalDate,
      bpm: child.bpm,
      trackNr: child.track,
      discNr: child.discNumber,
      trackGain: child.replayGain?.trackGain,
      albumGain: child.replayGain?.albumGain,
      fallbackGain: child.replayGain?.fallbackGain,
      bitDepth: child.bitDepth,
      bitRate: child.bitRate,
      contentType: child.contentType,
      sampleRate: child.samplingRate,
      size: child.size,
      suffix: child.suffix,
    );
  }
}

/// Builds the [Song] model from a cached `song_table` row, without a server
/// request: any code path that already has the metadata cached (the download
/// sync, the layout writer, the migrator) must not ask the server again.
Song songFromDbRow(SongTableData model) {
  return Song(
    id: model.id,
    coverId: model.coverId,
    title: model.title,
    displayArtist: model.displayArtist,
    artists: model.artists.map((a) => (id: a.id, name: a.name)),
    album: model.albumId != null
        ? (id: model.albumId!, name: model.albumName!)
        : null,
    genres: model.genres,
    duration: model.durationMs != null
        ? Duration(milliseconds: model.durationMs!)
        : null,
    bpm: model.bpm,
    trackNr: model.trackNr,
    discNr: model.discNr,
    trackGain: model.trackGain,
    albumGain: model.albumGain,
    fallbackGain: model.fallbackGain,
    originalDate: model.originalDate != null
        ? Date(
            year: model.originalDate!.year,
            month: model.originalDate!.month,
            day: model.originalDate!.day,
          )
        : null,
    releaseDate: model.releaseDate != null
        ? Date(
            year: model.releaseDate!.year,
            month: model.releaseDate!.month,
            day: model.releaseDate!.day,
          )
        : null,
    contentType: model.contentType,
    sampleRate: model.sampleRate,
    bitRate: model.bitRate,
    bitDepth: model.bitDepth,
  );
}
