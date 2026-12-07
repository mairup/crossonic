/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/local_library/local_aggregate_writer.dart';
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/drift.dart';
import 'package:drift/native.dart';

/// Deterministic local-library fixture for the read-path tests.
///
/// [buildLocalLibraryFixture] creates a fresh in-memory [db.Database] filled
/// with a fixed set of `local_songs` and `favorites` rows. Nothing reads the
/// clock, the file system or random state, so two builds produce the same
/// database and therefore byte-identical `LocalSubsonicService` output. The
/// golden capture test and the refactor parity test both build on this so
/// they compare against the same library.
///
/// Shapes covered (the ones the read paths branch on):
///   * single-artist albums across 1972..2026 with varied track counts,
///   * multi-artist albums (guest `artist`/`artists` under one `albumArtist`),
///     including a Various Artists compilation,
///   * albums carrying multiple genres across their tracks,
///   * two distinct albums sharing one name ("Greatest Hits"),
///   * starred songs/albums/artists plus a non-local favorites decoy,
///   * explicit cover ids, uuid-fallback covers and cover-less albums,
///   * album-less singles, null/zero years and an unknown codec,
///   * `pending` and `failed` rows that must never be served.
class LocalLibraryFixture {
  const LocalLibraryFixture();

  // -- artist names ---------------------------------------------------------
  static const alphaArtist = 'Alpha Artist';
  static const betaBand = 'Beta Band';
  static const gammaTrio = 'The Gamma Trio';
  static const deltaDj = 'Delta DJ';
  static const epsilonEnsemble = 'Epsilon Ensemble';
  static const oresundKvartett = 'Öresund Kvartett';
  static const guestVic = 'Guest Vic';
  static const fionaFeat = 'Fiona Feat';
  static const variousArtists = 'Various Artists';

  // -- album names ----------------------------------------------------------
  static const firstLight = 'First Light';
  static const neonHarvest = 'Neon Harvest';
  static const paperMaps = 'Paper Maps';
  static const ochre = 'Ochre';
  static const velvetHour = 'Velvet Hour';
  static const glassCorridors = 'Glass Corridors';
  static const gammaRays = 'Gamma Rays';
  static const liveAtTheAttic = 'Live at the Attic';
  static const chamberWorks = 'Chamber Works';
  static const winterSessions = 'Winter Sessions';
  static const greatestHits = 'Greatest Hits';
  static const collaborationVol1 = 'Collaboration Vol. 1';
  static const charityCompilation = 'Charity Compilation';

  // -- derived ids (same helpers the service uses) --------------------------
  static String get firstLightAlbumId => localAlbumId(firstLight, alphaArtist);
  static String get neonHarvestAlbumId =>
      localAlbumId(neonHarvest, alphaArtist);
  static String get paperMapsAlbumId => localAlbumId(paperMaps, alphaArtist);
  static String get ochreAlbumId => localAlbumId(ochre, alphaArtist);
  static String get velvetHourAlbumId => localAlbumId(velvetHour, betaBand);
  static String get glassCorridorsAlbumId =>
      localAlbumId(glassCorridors, betaBand);
  static String get gammaRaysAlbumId => localAlbumId(gammaRays, gammaTrio);
  static String get liveAtTheAtticAlbumId =>
      localAlbumId(liveAtTheAttic, gammaTrio);
  static String get chamberWorksAlbumId =>
      localAlbumId(chamberWorks, epsilonEnsemble);
  static String get winterSessionsAlbumId =>
      localAlbumId(winterSessions, oresundKvartett);
  static String get greatestHitsAlphaAlbumId =>
      localAlbumId(greatestHits, alphaArtist);
  static String get greatestHitsBetaAlbumId =>
      localAlbumId(greatestHits, betaBand);
  static String get collaborationVol1AlbumId =>
      localAlbumId(collaborationVol1, alphaArtist);
  static String get charityCompilationAlbumId =>
      localAlbumId(charityCompilation, variousArtists);

  static String get alphaArtistId => localArtistId(alphaArtist);
  static String get betaBandId => localArtistId(betaBand);
  static String get gammaTrioId => localArtistId(gammaTrio);
  static String get deltaDjId => localArtistId(deltaDj);
  static String get epsilonEnsembleId => localArtistId(epsilonEnsemble);
  static String get oresundKvartettId => localArtistId(oresundKvartett);
  static String get guestVicId => localArtistId(guestVic);
  static String get fionaFeatId => localArtistId(fionaFeat);
  static String get variousArtistsId => localArtistId(variousArtists);

  // -- starred rows ----------------------------------------------------------
  /// Indexed song uuids starred in the fixture.
  static const starredSongUuids = <String>[
    'fixture-a01-t01', // First Light 01
    'fixture-a04-t01', // Neon Harvest 01
    'fixture-s01', // Standalone Spark (album-less single)
  ];

  /// Starred album ids: First Light and Velvet Hour.
  static List<String> get starredAlbumIds =>
      [firstLightAlbumId, velvetHourAlbumId];

  /// Starred artist id: Beta Band.
  static String get starredArtistId => betaBandId;

  /// Genres exercised by the capture/parity calls.
  static const genres = <String>[
    'Rock',
    'Jazz',
    'Electronic',
    'Hip-Hop',
    'Classical',
    'Prog Rock',
  ];

  /// Fixed seed used by every random capture.
  static const randomSeed = 'golden-seed';
}

const _coverExplicit = 'explicit';
const _coverUuid = 'uuid';
const _coverNone = 'none';

/// One album of the fixture. [cover] selects the cover shape: an explicit
/// cover id shared by all tracks, a uuid-fallback cover (hasCover without
/// coverId), or no cover at all.
const _albumSpecs = <({
  String name,
  String albumArtist,
  int tracks,
  int year,
  List<String> genres,
  String cover,
  int discs,
})>[
  (
    name: LocalLibraryFixture.firstLight,
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 8,
    year: 1991,
    genres: ['Rock'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Second Wave',
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 6,
    year: 1997,
    genres: ['Rock', 'Pop'],
    cover: _coverUuid,
    discs: 1,
  ),
  (
    name: 'Static Bloom',
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 7,
    year: 2003,
    genres: ['Electronic'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.neonHarvest,
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 11,
    year: 2011,
    genres: ['Electronic', 'Synthpop'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.paperMaps,
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 6,
    year: 2019,
    genres: ['Folk'],
    cover: _coverNone,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.ochre,
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 5,
    year: 2024,
    genres: ['Ambient'],
    cover: _coverUuid,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.velvetHour,
    albumArtist: LocalLibraryFixture.betaBand,
    tracks: 8,
    year: 1985,
    genres: ['Jazz'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Northern Lines',
    albumArtist: LocalLibraryFixture.betaBand,
    tracks: 7,
    year: 1994,
    genres: ['Jazz', 'Soul'],
    cover: _coverUuid,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.glassCorridors,
    albumArtist: LocalLibraryFixture.betaBand,
    tracks: 10,
    year: 2007,
    genres: ['Indie Rock'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Amber Rooms',
    albumArtist: LocalLibraryFixture.betaBand,
    tracks: 6,
    year: 2015,
    genres: ['Indie Rock'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Tide Charts',
    albumArtist: LocalLibraryFixture.betaBand,
    tracks: 5,
    year: 2021,
    genres: ['Ambient', 'Jazz'],
    cover: _coverNone,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.gammaRays,
    albumArtist: LocalLibraryFixture.gammaTrio,
    tracks: 12,
    year: 1972,
    genres: ['Prog Rock'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.liveAtTheAttic,
    albumArtist: LocalLibraryFixture.gammaTrio,
    tracks: 8,
    year: 1978,
    genres: ['Prog Rock', 'Live'],
    cover: _coverExplicit,
    discs: 2,
  ),
  (
    name: 'Third Rail',
    albumArtist: LocalLibraryFixture.gammaTrio,
    tracks: 6,
    year: 2026,
    genres: ['Prog Rock'],
    cover: _coverUuid,
    discs: 1,
  ),
  (
    name: 'Basslines Vol. 1',
    albumArtist: LocalLibraryFixture.deltaDj,
    tracks: 10,
    year: 1999,
    genres: ['Hip-Hop'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Basslines Vol. 2',
    albumArtist: LocalLibraryFixture.deltaDj,
    tracks: 10,
    year: 2005,
    genres: ['Hip-Hop'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Midnight Transit',
    albumArtist: LocalLibraryFixture.deltaDj,
    tracks: 7,
    year: 2013,
    genres: ['Electronica'],
    cover: _coverNone,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.chamberWorks,
    albumArtist: LocalLibraryFixture.epsilonEnsemble,
    tracks: 14,
    year: 2001,
    genres: ['Classical'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Nocturnes',
    albumArtist: LocalLibraryFixture.epsilonEnsemble,
    tracks: 8,
    year: 2009,
    genres: ['Classical', 'Neo-Classical'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Öresund Lights',
    albumArtist: LocalLibraryFixture.oresundKvartett,
    tracks: 7,
    year: 2017,
    genres: ['Jazz', 'Nordic Jazz'],
    cover: _coverUuid,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.winterSessions,
    albumArtist: LocalLibraryFixture.oresundKvartett,
    tracks: 6,
    year: 2023,
    genres: ['Jazz'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.greatestHits,
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 5,
    year: 2010,
    genres: ['Rock', 'Compilation'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: LocalLibraryFixture.greatestHits,
    albumArtist: LocalLibraryFixture.betaBand,
    tracks: 5,
    year: 2012,
    genres: ['Jazz', 'Compilation'],
    cover: _coverExplicit,
    discs: 1,
  ),
  (
    name: 'Singles Collection',
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 4,
    year: 2020,
    genres: ['Rock'],
    cover: _coverNone,
    discs: 1,
  ),
];

/// Multi-artist albums: every track names a different `artist` (cycled from
/// [guests]) under one shared `albumArtist`.
const _multiArtistAlbumSpecs = <({
  String name,
  String albumArtist,
  int tracks,
  int year,
  List<String> guests,
  List<String> genres,
  String cover,
})>[
  (
    name: LocalLibraryFixture.collaborationVol1,
    albumArtist: LocalLibraryFixture.alphaArtist,
    tracks: 8,
    year: 2008,
    guests: [
      LocalLibraryFixture.guestVic,
      LocalLibraryFixture.fionaFeat,
      LocalLibraryFixture.alphaArtist,
    ],
    genres: ['Rock', 'Funk'],
    cover: _coverExplicit,
  ),
  (
    name: 'Collaboration Vol. 2',
    albumArtist: LocalLibraryFixture.betaBand,
    tracks: 8,
    year: 2016,
    guests: [
      LocalLibraryFixture.guestVic,
      LocalLibraryFixture.deltaDj,
      LocalLibraryFixture.betaBand,
    ],
    genres: ['Jazz', 'Hip-Hop'],
    cover: _coverNone,
  ),
  (
    name: LocalLibraryFixture.charityCompilation,
    albumArtist: LocalLibraryFixture.variousArtists,
    tracks: 16,
    year: 2018,
    guests: [
      LocalLibraryFixture.alphaArtist,
      LocalLibraryFixture.betaBand,
      LocalLibraryFixture.gammaTrio,
      LocalLibraryFixture.deltaDj,
      LocalLibraryFixture.epsilonEnsemble,
      LocalLibraryFixture.oresundKvartett,
      LocalLibraryFixture.guestVic,
      LocalLibraryFixture.fionaFeat,
    ],
    genres: [
      'Rock',
      'Jazz',
      'Prog Rock',
      'Electronic',
      'Classical',
      'Ambient',
    ],
    cover: _coverUuid,
  ),
];

/// Album-less singles. [year] and [genre] may be null on purpose.
const _singleSpecs = <({
  String title,
  String artist,
  int? year,
  String? genre,
})>[
  (
    title: 'Standalone Spark',
    artist: LocalLibraryFixture.alphaArtist,
    year: 2022,
    genre: 'Rock',
  ),
  (
    title: 'Lone Signal',
    artist: LocalLibraryFixture.deltaDj,
    year: null,
    genre: 'Electronic',
  ),
  (
    title: 'Quiet Room',
    artist: LocalLibraryFixture.epsilonEnsemble,
    year: 2014,
    genre: 'Classical',
  ),
  (
    title: 'Night Bus',
    artist: LocalLibraryFixture.guestVic,
    year: 2020,
    genre: null,
  ),
  (
    title: 'Static Hymn',
    artist: LocalLibraryFixture.gammaTrio,
    year: 1990,
    genre: 'Prog Rock',
  ),
];

/// Rows in a non-indexed state. The read paths filter on `state == indexed`,
/// so none of these may ever appear in a model. They share album names with
/// indexed albums on purpose: their exclusion is part of the capture.
const _unindexedSpecs = <({
  String album,
  String albumArtist,
  String title,
  String state,
  int track,
})>[
  (
    album: LocalLibraryFixture.firstLight,
    albumArtist: LocalLibraryFixture.alphaArtist,
    title: 'First Light 09',
    state: 'pending',
    track: 9,
  ),
  (
    album: LocalLibraryFixture.firstLight,
    albumArtist: LocalLibraryFixture.alphaArtist,
    title: 'First Light 10',
    state: 'pending',
    track: 10,
  ),
  (
    album: LocalLibraryFixture.neonHarvest,
    albumArtist: LocalLibraryFixture.alphaArtist,
    title: 'Neon Harvest 12',
    state: 'pending',
    track: 12,
  ),
  (
    album: LocalLibraryFixture.velvetHour,
    albumArtist: LocalLibraryFixture.betaBand,
    title: 'Velvet Hour 09',
    state: 'failed',
    track: 9,
  ),
  (
    album: LocalLibraryFixture.velvetHour,
    albumArtist: LocalLibraryFixture.betaBand,
    title: 'Velvet Hour 10',
    state: 'failed',
    track: 10,
  ),
  (
    album: LocalLibraryFixture.glassCorridors,
    albumArtist: LocalLibraryFixture.betaBand,
    title: 'Glass Corridors 11',
    state: 'failed',
    track: 11,
  ),
];

const _codecCycle = ['mp3', 'flac', 'ogg', 'opus', 'm4a'];
const _bitrateCycle = [320, 256, 192, 128];

/// Fixed instants; whole seconds so the value survives drift's dateTime
/// storage unchanged.
final DateTime _epoch = DateTime.utc(2026, 1, 1);

DateTime _dayAt(int days, {int hours = 0}) =>
    _epoch.add(Duration(days: days, hours: hours));

db.LocalSongsTableCompanion _songRow({
  required String uuid,
  required String path,
  required String title,
  required String artist,
  required List<String> artists,
  String? album,
  String? albumArtist,
  int? year,
  String? genre,
  required int discNumber,
  required int trackNumber,
  required int durationMs,
  required String codec,
  required int bitrate,
  required int sampleRate,
  required bool hasCover,
  required String? coverId,
  required String state,
  required DateTime lastModified,
  required DateTime scannedAt,
}) {
  return db.LocalSongsTableCompanion.insert(
    uuid: uuid,
    path: path,
    title: Value(title),
    artist: Value(artist),
    artists: Value(artists),
    album: Value(album),
    albumArtist: Value(albumArtist),
    discNumber: Value(discNumber),
    trackNumber: Value(trackNumber),
    year: Value(year),
    genre: Value(genre),
    durationMs: Value(durationMs),
    codec: Value(codec),
    bitrate: Value(bitrate),
    sampleRate: Value(sampleRate),
    hasCover: Value(hasCover),
    coverId: Value(coverId),
    state: Value(state),
    lastModified: lastModified,
    fileSize: Value(durationMs * 40),
    scannedAt: scannedAt,
  );
}

/// Builds the fixture database. Every call returns a fresh in-memory
/// database; close it when done.
///
/// Throws a [StateError] if the spec drifts away from the ids and starred
/// uuids exported on [LocalLibraryFixture], so a fixture edit cannot silently
/// invalidate the goldens.
Future<db.Database> buildLocalLibraryFixture() async {
  final database = db.Database(NativeDatabase.memory());
  final rows = <db.LocalSongsTableCompanion>[];

  void addAlbum({
    required String prefix,
    required String name,
    required String albumArtist,
    required int tracks,
    required int year,
    required List<String> genres,
    required String cover,
    required int scanDay,
    int discs = 1,
    List<String>? guestArtists,
    db.LocalSongsTableCompanion Function(db.LocalSongsTableCompanion)? tweak,
  }) {
    final scannedAt = _dayAt(scanDay);
    for (var track = 1; track <= tracks; track++) {
      final trackArtist = guestArtists == null
          ? albumArtist
          : guestArtists[(track - 1) % guestArtists.length];
      final title = '$name ${track.toString().padLeft(2, '0')}';
      final durationMs = (170 + ((scanDay * 13 + track * 7) % 130)) * 1000;
      final codec = name == LocalLibraryFixture.ochre && track == 5
          ? 'wav'
          : _codecCycle[(scanDay + track) % _codecCycle.length];
      var companion = _songRow(
        uuid: '$prefix-t${track.toString().padLeft(2, '0')}',
        path:
            'Fixture Music/$albumArtist/$name/'
            '${track.toString().padLeft(2, '0')} $title.$codec',
        title: title,
        artist: trackArtist,
        artists: guestArtists == null
            ? [trackArtist]
            : [albumArtist, trackArtist],
        album: name,
        albumArtist: albumArtist,
        year: year,
        genre: genres[(track - 1) % genres.length],
        discNumber: discs == 1
            ? 1
            : ((track - 1) * discs ~/ tracks) + 1,
        trackNumber: track,
        durationMs: durationMs,
        codec: codec,
        bitrate: _bitrateCycle[(scanDay + track) % _bitrateCycle.length],
        sampleRate: (scanDay + track) % 2 == 0 ? 44100 : 48000,
        hasCover: cover != _coverNone,
        coverId: cover == _coverExplicit ? 'cover-$prefix' : null,
        state: 'indexed',
        lastModified: scannedAt.add(Duration(hours: track)),
        scannedAt: scannedAt,
      );
      if (tweak != null) companion = tweak(companion);
      rows.add(companion);
    }
  }

  for (var i = 0; i < _albumSpecs.length; i++) {
    final spec = _albumSpecs[i];
    final prefix = 'fixture-a${(i + 1).toString().padLeft(2, '0')}';
    addAlbum(
      prefix: prefix,
      name: spec.name,
      albumArtist: spec.albumArtist,
      tracks: spec.tracks,
      year: spec.year,
      genres: spec.genres,
      cover: spec.cover,
      scanDay: 240 - 4 * i,
      discs: spec.discs,
      tweak: (companion) {
        // Winter Sessions carries a zero year, Chamber Works a null year.
        if (spec.name == LocalLibraryFixture.winterSessions &&
            companion.trackNumber.value == 6) {
          return companion.copyWith(year: const Value(0));
        }
        if (spec.name == LocalLibraryFixture.chamberWorks &&
            companion.trackNumber.value == 14) {
          return companion.copyWith(year: const Value<int?>(null));
        }
        return companion;
      },
    );
  }

  for (var i = 0; i < _multiArtistAlbumSpecs.length; i++) {
    final spec = _multiArtistAlbumSpecs[i];
    addAlbum(
      prefix: 'fixture-m${(i + 1).toString().padLeft(2, '0')}',
      name: spec.name,
      albumArtist: spec.albumArtist,
      tracks: spec.tracks,
      year: spec.year,
      genres: spec.genres,
      cover: spec.cover,
      scanDay: 144 - 4 * i,
      guestArtists: spec.guests,
    );
  }

  for (var i = 0; i < _singleSpecs.length; i++) {
    final spec = _singleSpecs[i];
    final uuid = 'fixture-s${(i + 1).toString().padLeft(2, '0')}';
    final durationMs = (200 + i * 17) * 1000;
    rows.add(
      _songRow(
        uuid: uuid,
        path: 'Fixture Music/Singles/$uuid.${_codecCycle[i % 5]}',
        title: spec.title,
        artist: spec.artist,
        artists: [spec.artist],
        year: spec.year,
        genre: spec.genre,
        discNumber: 1,
        trackNumber: i + 1,
        durationMs: durationMs,
        codec: _codecCycle[i % 5],
        bitrate: 320,
        sampleRate: 44100,
        hasCover: false,
        coverId: null,
        state: 'indexed',
        lastModified: _dayAt(120 - 2 * i, hours: 6),
        scannedAt: _dayAt(120 - 2 * i, hours: 6),
      ),
    );
  }

  for (var i = 0; i < _unindexedSpecs.length; i++) {
    final spec = _unindexedSpecs[i];
    final uuid = 'fixture-u${(i + 1).toString().padLeft(2, '0')}';
    rows.add(
      _songRow(
        uuid: uuid,
        path:
            'Fixture Music/${spec.albumArtist}/${spec.album}/'
            '${spec.track.toString().padLeft(2, '0')} ${spec.title}.mp3',
        title: spec.title,
        artist: spec.albumArtist,
        artists: [spec.albumArtist],
        album: spec.album,
        albumArtist: spec.albumArtist,
        year: 2000,
        genre: 'Rock',
        discNumber: 1,
        trackNumber: spec.track,
        durationMs: 210000,
        codec: 'mp3',
        bitrate: 320,
        sampleRate: 44100,
        hasCover: false,
        coverId: null,
        state: spec.state,
        lastModified: _dayAt(100 - i),
        scannedAt: _dayAt(100 - i),
      ),
    );
  }

  // Guard: the exported starred uuids must exist as indexed rows.
  final indexedUuids = rows
      .where((row) => row.state.value == 'indexed')
      .map((row) => row.uuid.value)
      .toSet();
  for (final uuid in LocalLibraryFixture.starredSongUuids) {
    if (!indexedUuids.contains(uuid)) {
      throw StateError('fixture spec drift: starred uuid $uuid missing');
    }
  }

  await database.transaction(() async {
    for (final row in rows) {
      await database.into(database.localSongsTable).insert(row);
    }
    for (final uuid in LocalLibraryFixture.starredSongUuids) {
      await database.into(database.favoritesTable).insert(
            db.FavoritesTableCompanion.insert(
              id: 'local:$uuid',
              starred: _dayAt(300, hours: 12),
              type: 'song',
            ),
          );
    }
    for (final albumId in LocalLibraryFixture.starredAlbumIds) {
      await database.into(database.favoritesTable).insert(
            db.FavoritesTableCompanion.insert(
              id: 'local:$albumId',
              starred: _dayAt(301, hours: 9),
              type: 'album',
            ),
          );
    }
    await database.into(database.favoritesTable).insert(
          db.FavoritesTableCompanion.insert(
            id: 'local:${LocalLibraryFixture.starredArtistId}',
            starred: _dayAt(302, hours: 18),
            type: 'artist',
          ),
        );
    // Decoy: a favorite scoped to another server. The read paths only honor
    // `local:`-prefixed ids, so this one must never surface.
    await database.into(database.favoritesTable).insert(
          db.FavoritesTableCompanion.insert(
            id: 'navidrome:r-deadbeef',
            starred: _dayAt(303),
            type: 'artist',
          ),
        );
  });

  // The rollup tables mirror what a completed scan would leave behind, so
  // the aggregate-serving read paths see the same library the raw paths do.
  await LocalAggregateWriter(database: database).rebuild();

  return database;
}