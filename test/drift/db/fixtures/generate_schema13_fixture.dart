// dart format width=80
/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// Generator for the schema-13 fixture database used by
// migration_13_fixture_test.dart (card t_202b4b0d).
//
// The fixture is a real file-based SQLite database at schema version 13 —
// the version shipped by the stable (build-36-era) release — seeded with
// representative rows so the 13→19 upgrade can be proven to preserve data.
// It is created with the same drift machinery the app itself uses to open a
// database (GeneratedDatabase's default migration strategy creates every
// table/index of `schema_v13.dart` and stamps `user_version = 13`), which is
// the most faithful reproduction of a production build-36 database available
// without running the old binary.
//
// Regenerate after changing the seed data with:
//
//   dart run test/drift/db/fixtures/generate_schema13_fixture.dart
//
// The committed binary lives next to this script as `schema13_seed.sqlite`.

import 'dart:io';

import 'package:drift/native.dart';

import '../generated/schema_v13.dart' as v13;

const updated = '2024-01-01T00:00:00.000Z';

// The v13-era app (commit bb8d835) mapped song.artists through
// ArtistRefListConverter and song.genres through StringListConverter — the
// SQL columns hold JSON, exactly as today's v19 converters read them. The
// generated schema_v13.dart test helper types these columns as plain String
// (drift_dev's JSON snapshots do not record converters), so the fixture has
// to seed the converter wire format by hand or the v19 Database would throw
// FormatException when it reads the rows back.
const auroraArtists = '[{"id":"artist-aurora","name":"Aurora Trio"}]';
const kaiArtists = '[{"id":"artist-kai","name":"Kai Matrix"}]';
const rockGenres = '["Rock"]';
const electronicGenres = '["Electronic"]';

Future<void> main(List<String> args) async {
  final out = File(
    args.isEmpty
        ? '${Directory.current.path}/test/drift/db/fixtures/'
              'schema13_seed.sqlite'
        : args.first,
  );
  if (out.existsSync()) out.deleteSync();

  final db = v13.DatabaseAtV13(NativeDatabase(out));
  // Opening instantiates the full schema-13 (all tables + indexes) and sets
  // user_version = 13.
  await db.customStatement('SELECT 1');

  const keyValue = <v13.KeyValueData>[
    v13.KeyValueData(key: 'theme', value: 'dark'),
    v13.KeyValueData(key: 'server.url', value: 'https://music.example'),
    v13.KeyValueData(key: 'queue_manager.current_song', value: 'song-1'),
  ];

  // Two artists, two albums, five tracks — enough to prove the song rows
  // (which carry artist/album denormalized in schema 13) survive.
  const songs = <v13.SongData>[
    v13.SongData(
      id: 'song-1',
      coverId: 'cover-1',
      title: 'First Light',
      displayArtist: 'Aurora Trio',
      artists: auroraArtists,
      albumId: 'album-1',
      albumName: 'Dawn Sessions',
      genres: rockGenres,
      durationMs: 214000,
      trackNr: 1,
      discNr: 1,
      updated: updated,
    ),
    v13.SongData(
      id: 'song-2',
      coverId: 'cover-1',
      title: 'Second Wind',
      displayArtist: 'Aurora Trio',
      artists: auroraArtists,
      albumId: 'album-1',
      albumName: 'Dawn Sessions',
      genres: rockGenres,
      durationMs: 198000,
      trackNr: 2,
      discNr: 1,
      updated: updated,
    ),
    v13.SongData(
      id: 'song-3',
      coverId: 'cover-2',
      title: 'Night Bloom',
      displayArtist: 'Kai Matrix',
      artists: kaiArtists,
      albumId: 'album-2',
      albumName: 'Neon Paths',
      genres: electronicGenres,
      durationMs: 243000,
      trackNr: 1,
      discNr: 1,
      updated: updated,
    ),
    v13.SongData(
      id: 'song-4',
      coverId: 'cover-2',
      title: 'Static Glow',
      displayArtist: 'Kai Matrix',
      artists: kaiArtists,
      albumId: 'album-2',
      albumName: 'Neon Paths',
      genres: electronicGenres,
      durationMs: 227000,
      trackNr: 2,
      discNr: 1,
      updated: updated,
    ),
    v13.SongData(
      id: 'song-5',
      coverId: 'cover-1',
      title: 'Bonus Track',
      displayArtist: 'Aurora Trio',
      artists: auroraArtists,
      albumId: 'album-1',
      albumName: 'Dawn Sessions',
      genres: rockGenres,
      releaseDate: '2024-03-15',
      durationMs: 185000,
      trackNr: 3,
      discNr: 1,
      updated: updated,
    ),
  ];

  const coverCache = <v13.CoverCacheData>[
    v13.CoverCacheData(
      coverId: 'cover-1',
      size: 512000,
      fileFullyWritten: 1,
      downloadTime: updated,
      validTill: '2025-01-01T00:00:00.000Z',
      fileSizeKB: 500,
    ),
    v13.CoverCacheData(
      coverId: 'cover-2',
      size: 486000,
      fileFullyWritten: 1,
      downloadTime: updated,
      validTill: '2025-01-01T00:00:00.000Z',
      fileSizeKB: 475,
    ),
  ];

  const playlists = <v13.PlaylistData>[
    v13.PlaylistData(
      id: 'playlist-1',
      name: 'Roadtrip',
      songCount: 3,
      durationMs: 656000,
      created: updated,
      changed: updated,
      download: 0,
    ),
    v13.PlaylistData(
      id: 'playlist-2',
      name: 'Focus',
      comment: 'deep work',
      songCount: 2,
      durationMs: 470000,
      created: updated,
      changed: updated,
      download: 1,
    ),
  ];

  const playlistSongs = <v13.PlaylistSongData>[
    v13.PlaylistSongData(id: 1, playlistId: 'playlist-1', index: 0, songId: 'song-1'),
    v13.PlaylistSongData(id: 2, playlistId: 'playlist-1', index: 1, songId: 'song-2'),
    v13.PlaylistSongData(id: 3, playlistId: 'playlist-1', index: 2, songId: 'song-5'),
    v13.PlaylistSongData(id: 4, playlistId: 'playlist-2', index: 0, songId: 'song-3'),
    v13.PlaylistSongData(id: 5, playlistId: 'playlist-2', index: 1, songId: 'song-4'),
  ];

  const queues = <v13.QueueData>[
    v13.QueueData(id: 'queue-1', name: 'Main', currentIndex: 1, loop: 0),
  ];

  const queueSongs = <v13.QueueSongData>[
    v13.QueueSongData(id: 1, queueId: 'queue-1', index: 0, songId: 'song-1'),
    v13.QueueSongData(id: 2, queueId: 'queue-1', index: 1, songId: 'song-2'),
  ];

  const favorites = <v13.FavoritesData>[
    v13.FavoritesData(id: 'song-1', starred: updated, type: 'song'),
  ];

  const scrobbles = <v13.ScrobbleData>[
    v13.ScrobbleData(
      songId: 'song-1',
      startTime: updated,
      listenDurationMs: 214000,
      songDurationMs: 214000,
    ),
  ];

  const songDownloads = <v13.SongDownloadData>[
    v13.SongDownloadData(songId: 'song-3', added: updated),
  ];

  await db.batch((batch) {
    batch.insertAll(db.keyValue, keyValue);
    batch.insertAll(db.song, songs);
    batch.insertAll(db.coverCache, coverCache);
    batch.insertAll(db.playlist, playlists);
    batch.insertAll(db.playlistSong, playlistSongs);
    batch.insertAll(db.queue, queues);
    batch.insertAll(db.queueSong, queueSongs);
    batch.insertAll(db.favorites, favorites);
    batch.insertAll(db.scrobble, scrobbles);
    batch.insertAll(db.songDownload, songDownloads);
  });

  final version = await db
      .customSelect('PRAGMA user_version')
      .get()
      .then((rows) => rows.first.data['user_version']);
  await db.close();

  if (version != 13) {
    stderr.writeln('FAIL: fixture user_version is $version, expected 13');
    exit(1);
  }
  stdout.writeln('Wrote schema-13 fixture: ${out.path}');
  stdout.writeln(
    'seeded: ${keyValue.length} key_value, ${songs.length} song, '
    '${coverCache.length} cover_cache, ${playlists.length} playlist, '
    '${playlistSongs.length} playlist_song, ${queues.length} queue, '
    '${queueSongs.length} queue_song, ${favorites.length} favorite, '
    '${scrobbles.length} scrobble, ${songDownloads.length} song_download',
  );
}