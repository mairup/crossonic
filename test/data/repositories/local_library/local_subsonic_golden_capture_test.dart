/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_subsonic_service.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden_serialization.dart';
import 'local_library_fixture.dart';

/// Golden capture of the local Subsonic read paths.
///
/// The fixture library ([buildLocalLibraryFixture]) goes through every public
/// read method of [LocalSubsonicService] and the returned models are
/// serialized canonically (sorted keys, UTC dates — see
/// `golden_serialization.dart`) into `test/fixtures/local_library/golden/`.
///
/// Normal run: compares the current implementation's output against the
/// committed goldens and fails listing every diff.
/// Regenerate: `UPDATE_GOLDEN=1 flutter test
/// test/data/repositories/local_library/local_subsonic_golden_capture_test.dart`
/// rewrites the files; running the capture twice must produce identical
/// bytes. The refactor parity test reuses the same fixture builder and the
/// same canonical encoder, so it compares like with like.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const goldenDir = 'test/fixtures/local_library/golden';
  final updateGoldens = Platform.environment['UPDATE_GOLDEN'] == '1';

  late db.Database database;
  late LocalSubsonicService service;

  final con = Connection(
    baseUri: Uri.parse('local://local'),
    auth: EmptyAuth(),
    supportsPost: false,
    serverId: 'local',
  );

  setUp(() async {
    database = await buildLocalLibraryFixture();
    service = LocalSubsonicService(
      database: database,
      library: LocalLibrarySource(database: database),
    );
  });

  tearDown(() async {
    await database.close();
  });

  test('local read paths match the golden capture', () async {
    final seed = LocalLibraryFixture.randomSeed;

    final calls = <String, Future<Result<Object?>>>{
      // -- artists ------------------------------------------------------------
      'getArtists': service.getArtists(con),
      'getArtist_alpha': service.getArtist(con, LocalLibraryFixture.alphaArtistId),
      'getArtist_beta': service.getArtist(con, LocalLibraryFixture.betaBandId),
      'getArtist_gamma': service.getArtist(con, LocalLibraryFixture.gammaTrioId),
      'getArtist_delta': service.getArtist(con, LocalLibraryFixture.deltaDjId),
      'getArtist_epsilon': service.getArtist(con, LocalLibraryFixture.epsilonEnsembleId),
      'getArtist_oresund': service.getArtist(con, LocalLibraryFixture.oresundKvartettId),
      // guest-only artists: owned albums empty, appearances carry them
      'getArtist_guestVic': service.getArtist(con, LocalLibraryFixture.guestVicId),
      'getArtist_fionaFeat': service.getArtist(con, LocalLibraryFixture.fionaFeatId),
      'getArtist_variousArtists': service.getArtist(
        con,
        LocalLibraryFixture.variousArtistsId,
      ),
      'getArtist_missing': service.getArtist(con, 'r-doesnotexist'),

      // -- album list: every sort the current code supports ------------------
      'getAlbumList2_newest': service.getAlbumList2(
        con,
        AlbumListType.newest,
        size: 30,
      ),
      'getAlbumList2_recent': service.getAlbumList2(
        con,
        AlbumListType.recent,
        size: 30,
      ),
      'getAlbumList2_highest': service.getAlbumList2(
        con,
        AlbumListType.highest,
        size: 30,
      ),
      'getAlbumList2_frequent': service.getAlbumList2(
        con,
        AlbumListType.frequent,
        size: 30,
        seed: seed,
      ),
      'getAlbumList2_random': service.getAlbumList2(
        con,
        AlbumListType.random,
        size: 30,
        seed: seed,
      ),
      'getAlbumList2_alphabeticalByName': service.getAlbumList2(
        con,
        AlbumListType.alphabeticalByName,
        size: 30,
      ),
      'getAlbumList2_alphabeticalByArtist': service.getAlbumList2(
        con,
        AlbumListType.alphabeticalByArtist,
        size: 30,
      ),
      'getAlbumList2_starred': service.getAlbumList2(
        con,
        AlbumListType.starred,
        size: 30,
      ),
      'getAlbumList2_byYear': service.getAlbumList2(
        con,
        AlbumListType.byYear,
        size: 30,
      ),
      'getAlbumList2_byYear_2000to2015': service.getAlbumList2(
        con,
        AlbumListType.byYear,
        size: 30,
        fromYear: 2000,
        toYear: 2015,
      ),
      // fromYear > toYear flips the current code into a descending year sort
      'getAlbumList2_byYear_reversed': service.getAlbumList2(
        con,
        AlbumListType.byYear,
        size: 30,
        fromYear: 2015,
        toYear: 2000,
      ),
      'getAlbumList2_byGenre': service.getAlbumList2(
        con,
        AlbumListType.byGenre,
        size: 30,
      ),
      'getAlbumList2_byGenre_rock': service.getAlbumList2(
        con,
        AlbumListType.byGenre,
        size: 30,
        genre: 'Rock',
      ),
      'getAlbumList2_byGenre_jazz': service.getAlbumList2(
        con,
        AlbumListType.byGenre,
        size: 30,
        genre: 'Jazz',
      ),
      'getAlbumList2_newest_paged': service.getAlbumList2(
        con,
        AlbumListType.newest,
        size: 5,
        offset: 5,
      ),

      // -- genres ---------------------------------------------------------------
      'getGenres': service.getGenres(con),

      // -- songs by genre --------------------------------------------------------
      for (final genre in LocalLibraryFixture.genres)
        'getSongsByGenre_${_slug(genre)}': service.getSongsByGenre(
          con,
          genre,
          count: 30,
        ),

      // -- random songs: fixed seed ---------------------------------------------
      'getRandomSongs_seed': service.getRandomSongs(
        con,
        size: 30,
        seed: seed,
      ),
      'getRandomSongs_seed_genre': service.getRandomSongs(
        con,
        size: 20,
        seed: seed,
        genre: 'Rock',
      ),
      'getRandomSongs_seed_years': service.getRandomSongs(
        con,
        size: 20,
        seed: seed,
        fromYear: 2010,
        toYear: 2026,
      ),

      // -- search -----------------------------------------------------------------
      'search3_alpha': service.search3(con, 'alpha'),
      'search3_firstLight': service.search3(con, 'First Light'),
      'search3_velvet': service.search3(con, 'Velvet'),
      'search3_guestVic': service.search3(con, 'Guest Vic'),
      'search3_nomatch': service.search3(con, 'zzz-no-such-thing'),
      'search3_empty': service.search3(con, ''),
      'search3_paged': service.search3(
        con,
        'a',
        artistCount: 5,
        albumCount: 5,
        songCount: 5,
      ),
      'search3_onlyAlbumArtists': service.search3(
        con,
        'a',
        onlyAlbumArtists: true,
      ),

      // -- releases: album detail, appearances, alternate versions ---------------
      'getAlbum_firstLight': service.getAlbum(con, LocalLibraryFixture.firstLightAlbumId),
      'getAlbum_neonHarvest': service.getAlbum(con, LocalLibraryFixture.neonHarvestAlbumId),
      'getAlbum_paperMaps_nocover': service.getAlbum(
        con,
        LocalLibraryFixture.paperMapsAlbumId,
      ),
      'getAlbum_greatestHitsAlpha': service.getAlbum(
        con,
        LocalLibraryFixture.greatestHitsAlphaAlbumId,
      ),
      'getAlbum_greatestHitsBeta': service.getAlbum(
        con,
        LocalLibraryFixture.greatestHitsBetaAlbumId,
      ),
      'getAlbum_liveAtTheAttic_2discs': service.getAlbum(
        con,
        LocalLibraryFixture.liveAtTheAtticAlbumId,
      ),
      'getAlbum_charityCompilation': service.getAlbum(
        con,
        LocalLibraryFixture.charityCompilationAlbumId,
      ),
      'getAlbum_missing': service.getAlbum(con, 'a-doesnotexist'),
      'getAppearsOn_guestVic': service.getAppearsOn(con, LocalLibraryFixture.guestVicId),
      'getAppearsOn_deltaDj': service.getAppearsOn(con, LocalLibraryFixture.deltaDjId),
      'getAppearsOn_alphaArtist': service.getAppearsOn(con, LocalLibraryFixture.alphaArtistId),
      'getAppearsOn_variousArtists': service.getAppearsOn(
        con,
        LocalLibraryFixture.variousArtistsId,
      ),
      'getAlternateVersions_greatestHitsAlpha':
          service.getAlternateAlbumVersions(
            con,
            LocalLibraryFixture.greatestHitsAlphaAlbumId,
          ),
      'getAlternateVersions_greatestHitsBeta':
          service.getAlternateAlbumVersions(
            con,
            LocalLibraryFixture.greatestHitsBetaAlbumId,
          ),
      'getAlternateVersions_missing': service.getAlternateAlbumVersions(
        con,
        'a-doesnotexist',
      ),

      // -- songs: sort modes and filters ------------------------------------------
      'getSongs_title': service.getSongs(con, count: 30),
      'getSongs_release': service.getSongs(
        con,
        orderBy: SongsSortMode.release,
        count: 30,
      ),
      'getSongs_random': service.getSongs(
        con,
        orderBy: SongsSortMode.random,
        seed: seed,
        count: 30,
      ),
      'getSongs_starred': service.getSongs(con, starred: true, count: 30),
      'getSongs_added': service.getSongs(
        con,
        orderBy: SongsSortMode.added,
        count: 30,
      ),
      'getSongs_genre_rock': service.getSongs(
        con,
        genres: const ['Rock'],
        count: 30,
      ),
      'getSongs_artist_alpha': service.getSongs(
        con,
        artistIds: [LocalLibraryFixture.alphaArtistId],
        count: 30,
      ),
      'getSongs_album_firstLight': service.getSongs(
        con,
        albumIds: [LocalLibraryFixture.firstLightAlbumId],
        count: 30,
      ),
      // bpm is not stored locally: the current code answers with an empty list
      'getSongs_bpm': service.getSongs(con, minBpm: 100, maxBpm: 140),

      // -- single song: indexed row, pending row, unknown row --------------------
      'getSong_firstLight01': service.getSong(con, 'fixture-a01-t01'),
      'getSong_pending_notServed': service.getSong(con, 'fixture-u01'),
      'getSong_missing': service.getSong(con, 'fixture-nope'),

      // -- starred ------------------------------------------------------------------
      'getStarred2': service.getStarred2(con),
    };

    final outputs = <String, String>{};
    for (final entry in calls.entries) {
      outputs[entry.key] = canonicalGoldenJson(resultToJson(await entry.value));
    }

    if (updateGoldens) {
      final directory = Directory(goldenDir);
      if (!directory.existsSync()) directory.createSync(recursive: true);
      for (final entry in outputs.entries) {
        File('$goldenDir/${entry.key}.json').writeAsStringSync(entry.value);
      }
      // surfaces in the test log which goldens were (re)written
      // ignore: avoid_print
      print('wrote ${outputs.length} golden files to $goldenDir');
      return;
    }

    final problems = <String>[];
    for (final entry in outputs.entries) {
      final file = File('$goldenDir/${entry.key}.json');
      if (!file.existsSync()) {
        problems.add('${entry.key}: missing golden file');
        continue;
      }
      if (file.readAsStringSync() != entry.value) {
        problems.add('${entry.key}: output differs from golden');
      }
    }
    expect(
      problems,
      isEmpty,
      reason:
          'golden mismatches vs the current implementation:\n'
          '${problems.join('\n')}\n'
          'If the change is intended, regenerate with UPDATE_GOLDEN=1.',
    );
  });
}

String _slug(String value) =>
    value.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '_');