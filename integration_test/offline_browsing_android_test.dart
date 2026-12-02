/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/local_library/local_index_ids.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/album/album_page.dart';
import 'package:crossonic/ui/artist/artist_page.dart';
import 'package:crossonic/ui/home/components/release_list.dart';
import 'package:crossonic/ui/home/components/releases_datasource.dart';
import 'package:crossonic/ui/home/components/release_list_viewmodel.dart';
import 'package:crossonic/ui/home/home_page.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

/// The airplane-mode device proof for the local-first browsing card:
/// home, browse, album detail and playback all from the local index, with no
/// server registered, no login, and no network.
///
/// Harness contract (the shell script drives it):
/// - the fixture library is pushed into the app's private external files dir as
///   `local_library` (adb: /storage/emulated/0/Android/data/PKG/files/local_library),
/// - the device is in airplane mode,
/// - evidence lines are appended to `offline_browsing_evidence.txt` in that
///   same dir, which the harness reads back with adb.
const _albums = ['First Album', 'Second Album', 'Split Album', 'Solo EP'];
const _secondAlbumTracks = ['Alpha', 'Beta', 'Gamma', 'Delta', 'Epsilon'];
const _audioExts = {'.mp3', '.ogg', '.opus', '.flac', '.m4a'};

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'browse a local album and play its file with no network',
    (tester) async {
      final ext = await getExternalStorageDirectory();
      if (ext == null) {
        fail('the app has no external files dir on this device');
      }
      final libDir = p.join(ext.path, 'local_library');
      final evidence = File(p.join(ext.path, 'offline_browsing_evidence.txt'));

      void record(String line) {
        // debugPrint is forwarded through the integration-test protocol into the
        // run log; raw stdout on a device app is not captured by the runner.
        debugPrint(line);
        try {
          evidence.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
        } catch (_) {
          // Evidence is best-effort; a failed write must not fail the test.
        }
      }
      // Start the evidence file fresh so it only describes this run.
      try {
        evidence.writeAsStringSync('', mode: FileMode.write, flush: true);
      } catch (_) {}
      record('RUN airplane-mode offline browsing proof');

      Future<void> pump() => tester.pump(const Duration(milliseconds: 250));
      Future<bool> waitFor(bool Function() condition, {int seconds = 30}) =>
          _waitFor(tester, pump, condition,
              timeout: Duration(seconds: seconds));

      // 1. Materialise the fixture library on the device from the app's own
      // asset bundle. A reinstall wipes app data, so a host-side `adb push`
      // cannot survive into the run; the assets ride inside the installed APK.
      const fixtureAssets = <String>[
        'test/fixtures/local_library/Test Artist/First Album (2019)/01 - Opening Track.mp3',
        'test/fixtures/local_library/Test Artist/First Album (2019)/02 - Third Track.ogg',
        'test/fixtures/local_library/Test Artist/First Album (2019)/03 - Fourth Track.flac',
        'test/fixtures/local_library/Test Artist/First Album (2019)/04 - Bonus Disc Track.mp3',
        'test/fixtures/local_library/Test Artist/First Album (2019)/05 - Corrupt.mp3',
        'test/fixtures/local_library/Test Artist/Second Album (2021)/01 - Alpha.mp3',
        'test/fixtures/local_library/Test Artist/Second Album (2021)/01 - Alpha.lrc',
        'test/fixtures/local_library/Test Artist/Second Album (2021)/02 - Beta.ogg',
        'test/fixtures/local_library/Test Artist/Second Album (2021)/03 - Gamma.flac',
        'test/fixtures/local_library/Test Artist/Second Album (2021)/04 - Delta.opus',
        'test/fixtures/local_library/Test Artist/Second Album (2021)/05 - Epsilon.m4a',
        'test/fixtures/local_library/Other Artist/Split Album (2020)/01 - One.flac',
        'test/fixtures/local_library/Other Artist/Split Album (2020)/02 - Two.ogg',
        'test/fixtures/local_library/Other Artist/Split Album (2020)/03 - Three.ogg',
        'test/fixtures/local_library/Other Artist/Split Album (2020)/04 - Four.opus',
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/01 - Solo.mp3',
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/01 - Solo.lrc',
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/02 - Live.m4a',
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/03 - Studio.opus',
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/04 - Broken.flac',
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/05 - Encore.m4a',
        'test/fixtures/local_library/Other Artist/Solo EP (2022)/06 - Acoustic.ogg',
      ];
      final root = Directory(libDir);
      if (root.existsSync()) root.deleteSync(recursive: true);
      root.createSync(recursive: true);
      for (final a in fixtureAssets) {
        final data = await rootBundle.load(a);
        final f = File(p.join(libDir, a.replaceFirst(
            'test/fixtures/local_library/', '')));
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync(data.buffer.asUint8List(), flush: true);
      }
      final pushed = Directory(libDir)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => _audioExts.contains(p.extension(f.path).toLowerCase()))
          .toList();
      record('DEVICE fixture dir $libDir: ${pushed.length} audio files '
          'from asset bundle');
      expect(pushed.length, 20,
          reason: 'the fixture library must materialise inside $libDir');

      // 2. Seed the one local-library setting through the app's own key-value
      // store, then index the folder through the app's own local library source.
      app.main();
      expect(
        await waitFor(() => find.byType(MainPage).evaluate().isNotEmpty,
            seconds: 90),
        true,
        reason: 'the app must open on home with no server and no login',
      );
      record('HOME entered: no server registered, no login, airplane mode');

      final ctx = tester.element(find.byType(MainPage));
      final local = Provider.of<LocalLibrarySource>(ctx, listen: false);
      final db = Provider.of<Database>(ctx, listen: false);
      await Provider.of<KeyValueRepository>(ctx, listen: false)
          .store('sync.download.dir', libDir);
      record('SEEDED sync.download.dir=$libDir through the app store');
      local.folder = libDir;
      final report = await local.scan();
      record('SCAN indexed=${report.indexed} updated=${report.updated} '
          'skipped=${report.skipped} unreadable=${report.unreadable} '
          'removed=${report.removed} covers=${report.coversExtracted}');
      // The app data survives reinstalling the APK, so a second run sees the
      // files as already indexed and reports them as updates. Assert the
      // resulting index, not the scan delta.
      expect(report.indexed + report.updated + report.skipped + report.unreadable, 20,
          reason: 'every fixture file must be accounted for by the scan');

      final rows = await db
          .customSelect(
            "SELECT uuid, title, album, album_artist FROM local_songs "
                "WHERE state = 'indexed'",
          )
          .get();
      final albumKeys = {
        for (final r in rows)
          '${r.read<String?>('album')} / ${r.read<String?>('album_artist')}'
      };
      record('INDEX rows=${rows.length} album groups=${albumKeys.length} '
          '$albumKeys');
      expect(rows.length, 18);
      expect(albumKeys.length, 4);

      // Probe the home's own data path: the repository the sections read.
      final repo = Provider.of<SubsonicRepository>(ctx, listen: false);
      final probe = await repo.getAlbums(AlbumsSortMode.recentlyAdded, 20);
      record('PROBE getAlbums: ${probe is Ok ? 'ok' : 'err'} '
          'albums=${(probe as Ok<Iterable<Album>>).value.map((a) => a.name).toList()}');

      // 5. Home shows the local library: its sections fetched an empty index
      // before the scan, so switch to the home tab and ask it to reload. The
      // home viewmodel lives inside MainPage, so read it from the home page.
      await tester.tap(find.text('Home'));
      await pump();
      final homeCtx = tester.element(find.byType(HomePage));
      final homeVm = Provider.of<HomeViewModel>(homeCtx, listen: false);
      final secVm = HomeReleaseListViewModel(
        refreshStream: null,
        dataSource: ReleasesDataSource(
          mode: AlbumsSortMode.recentlyAdded,
          repository: repo,
        ),
        homeViewModel: homeVm,
      );
      try {
        await tester.pump(const Duration(seconds: 5));
        record('PROBE section viewmodel: status=${secVm.status} '
            'albums=${secVm.albums.map((a) => a.name).toList()}');
      } catch (e) {
        record('PROBE section viewmodel: pump threw $e');
      }
      secVm.dispose();
      homeVm.refresh(true);
      await tester.pump(const Duration(seconds: 5));

      // Read the app's own section viewmodels.
      final appSecStatus = <String, String>{};
      for (final w in tester.widgetList(find.byType(HomeReleaseList))) {
        final sec = w as HomeReleaseList;
        final el = tester.element(find.byWidget(sec));
        final vm = Provider.of<HomeReleaseListViewModel>(el, listen: false);
        appSecStatus[sec.title] =
            '${vm.status} albums=${vm.albums.map((a) => a.name).toList()}';
      }
      record('APP sections: $appSecStatus');
      await tester.pump(const Duration(seconds: 5));
      final rendered = tester
          .widgetList(find.byType(Text))
          .whereType<Text>()
          .map((t) => t.data)
          .where((s) => s != null && s.isNotEmpty)
          .take(60)
          .toList();
      final renderedRich = tester
          .widgetList(find.byType(RichText))
          .whereType<RichText>()
          .map((r) => r.text.toPlainText())
          .take(60)
          .toList();
      record('HOME rendered: $rendered');
      record('HOME renderedRich: $renderedRich');
      final homeAlbums = <String>{};
      final homeOk = await waitFor(() {
        for (final a in _albums) {
          if (find.textContaining(a, findRichText: true).evaluate().isNotEmpty) {
            homeAlbums.add(a);
          }
        }
        return homeAlbums.isNotEmpty;
      });
      record('HOME local content: ${homeOk ? 'visible' : 'NOT visible'} '
          'albums=${homeAlbums.toList()}');
      expect(homeOk, true,
          reason: 'home must show the local library when disconnected');

      // 6. Browse tab: the album list is the merged registry's local source.
      await tester.tap(find.text('Browse'));
      await pump();
      expect(await waitFor(() => find.text('Releases').evaluate().isNotEmpty),
          true,
          reason: 'the browse tab must open');
      await tester.tap(find.text('Releases'));
      final listed = <String>{};
      final browseOk = await waitFor(() {
        for (final a in _albums) {
          if (find.textContaining(a, findRichText: true).evaluate().isNotEmpty) {
            listed.add(a);
          }
        }
        return listed.length == _albums.length;
      });
      record('BROWSE album list: ${listed.length}/4 albums $listed');
      expect(browseOk, true,
          reason: 'the browse album list must show all 4 local albums');

      // 7. Album detail renders from the local source.
      await tester.tap(find.textContaining("Second Album", findRichText: true).first);
      await pump();
      final albumScrollable = find
          .descendant(
              of: find.byType(AlbumPage), matching: find.byType(Scrollable))
          .first;
      // the track list is lazy: bring the last row on-screen first
      await tester.scrollUntilVisible(find.text('Epsilon'), 120,
          scrollable: albumScrollable);
      final tracks = <String>{};
      final albumDetailOk = await waitFor(() {
        for (final t in _secondAlbumTracks) {
          if (find.text(t).evaluate().isNotEmpty) tracks.add(t);
        }
        return tracks.length == _secondAlbumTracks.length;
      });
      record('ALBUM Second Album tracks: ${tracks.length}/5 $tracks');
      expect(albumDetailOk, true,
          reason: 'album detail must render all 5 tracks of the local album');

      // 8. Play a track: the player resolves the local file and plays it.
      final playback = Provider.of<PlaybackManager>(
          tester.element(find.byType(AlbumPage)),
          listen: false);
      await tester.tap(find.text('Alpha'));
      final playing = await waitFor(() => playback.player.playingLocalFile,
          seconds: 45);
      final currentId = playback.queue.current.value?.id;
      final localPath = currentId == null ? null : await local.localPathFor(currentId);
      record('PLAY request: current=$currentId local-file=$localPath');
      expect(playing, true, reason: 'the player must play from the local file');
      expect(localPath, isNotNull,
          reason: 'the played song must resolve to an indexed local file');

      final pos1 = playback.player.position;
      await Future<void>.delayed(const Duration(seconds: 4));
      await pump();
      final pos2 = playback.player.position;
      record('PLAY state: status=${playback.player.playbackStatus.value.name} '
          'local=${playback.player.playingLocalFile} '
          'position ${pos1.inMilliseconds}ms -> ${pos2.inMilliseconds}ms');
      expect(pos2 > pos1, true,
          reason: 'playback position must advance ($pos1 -> $pos2)');

      // 9. The artist detail page renders from the local index. The artist id
      // is the app's own derivation of the normalized name, so the page is
      // opened exactly as a share link opens it.
      final artistId = localArtistId('Test Artist');
      tester.element(find.byType(MainPage)).router.push(ArtistRoute(artistId: artistId));
      expect(
        await waitFor(() => find.byType(ArtistPage).evaluate().isNotEmpty),
        true,
        reason: 'the artist page must open for the local artist id',
      );
      final artistAlbums = <String>{};
      final artistOk = await waitFor(() {
        for (final a in ['First Album', 'Second Album']) {
          if (find.textContaining(a, findRichText: true).evaluate().isNotEmpty) {
            artistAlbums.add(a);
          }
        }
        return artistAlbums.length == 2;
      });
      record('ARTIST Test Artist albums: ${artistAlbums.length}/2 $artistAlbums');
      expect(artistOk, true,
          reason: 'the artist page must list the albums of the local artist');

      // 10. Leave the player stopped so the device is clean, and drain the
      // stop events inside the test: a platform event arriving after teardown
      // reaches a disposed NowPlayingViewModel, which the runner reports as a
      // test failure.
      await playback.player.stop();
      for (int i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await pump();
      }
      record('CLEANUP player stopped, '
          'status=${playback.player.playbackStatus.value.name}');
    },
  );
}

/// Pumps real frames with real wall-clock delays until [condition] holds or the
/// timeout passes. Integration tests run the real clock, so this drives the UI
/// forward without a fake async zone.
Future<bool> _waitFor(
  WidgetTester tester,
  Future<void> Function() pump,
  bool Function() condition, {
  required Duration timeout,
  Duration interval = const Duration(milliseconds: 250),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await pump();
    if (condition()) return true;
    await Future<void>.delayed(interval);
  }
  return condition();
}
