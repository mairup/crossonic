/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/ui/album/album_page.dart';
import 'package:crossonic/ui/home/components/first_run_folder_card.dart';
import 'package:crossonic/ui/home/home_page.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

/// The fresh-install device proof for the zero-server first run: a clean app
/// data state opens on home showing the folder card, the music folder is chosen
/// through the platform's own folder picker, the folder indexes, and the
/// library is browsable and playable from it. No server, no login.
///
/// The fixture library lives at [_targetDir] on the device, pushed by the run
/// script before this test starts (app data is cleared, so a host-side push
/// cannot be materialised from the asset bundle inside a SAF folder).
const _targetDir = '/storage/emulated/0/Music/CrossonicE2E';
const _albums = ['First Album', 'Second Album', 'Split Album', 'Solo EP'];
const _secondAlbumTracks = ['Alpha', 'Beta', 'Gamma', 'Delta', 'Epsilon'];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'fresh install: pick a music folder, browse it, play it',
    (tester) async {
      final ext = await getExternalStorageDirectory();
      if (ext == null) {
        fail('the app has no external files dir on this device');
      }
      final evidence = File(p.join(ext.path, 'first_run_evidence.txt'));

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
      record('RUN fresh-install first-run proof, fixture dir $_targetDir');

      Future<void> pump() => tester.pump(const Duration(milliseconds: 250));
      Future<bool> waitFor(bool Function() condition, {int seconds = 30}) =>
          _waitFor(tester, pump, condition,
              timeout: Duration(seconds: seconds));

      // Polls the app's own state without pumping: the platform folder picker
      // is a native activity that covers the app, and the app's isolate keeps
      // answering database queries while the picker is in front.
      Future<T> poll<T>(Future<T> Function() read, bool Function(T) done,
          {int seconds = 180}) async {
        final deadline = DateTime.now().add(Duration(seconds: seconds));
        while (DateTime.now().isBefore(deadline)) {
          final value = await read();
          if (done(value)) return value;
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        return await read();
      }

      // 1. Fresh app data: no server, no stored folder. The app opens on home.
      // The fixture library is at [_targetDir] on the device (pushed by the run
      // script); the app cannot list it here — scoped storage grants access only
      // through the SAF tree the user picks, so its presence is proven by the
      // scan that runs once the folder is chosen.
      app.main();
      expect(
        await waitFor(() => find.byType(MainPage).evaluate().isNotEmpty,
            seconds: 90),
        true,
        reason: 'the app must open on home with no server and no login',
      );
      final ctx = tester.element(find.byType(MainPage));
      final auth = Provider.of<AuthRepository>(ctx, listen: false);
      final keyValue = Provider.of<KeyValueRepository>(ctx, listen: false);
      final db = Provider.of<Database>(ctx, listen: false);
      final local = Provider.of<LocalLibrarySource>(ctx, listen: false);

      final storedAtStart = await keyValue.loadString('sync.download.dir');
      record('FRESH servers=${auth.servers.map((s) => s.isLocal ? 'local' : s.uri.toString()).toList()} '
          'active=${auth.activeServerId} stored-folder=$storedAtStart');
      expect(auth.servers.where((s) => !s.isLocal).isEmpty, true,
          reason: 'a fresh install must have no server registered');
      expect(storedAtStart, null,
          reason: 'a fresh install must have no sync folder stored');

      // 3. Home shows the first-run card: the folder picker is the entry point.
      // The tab router builds its pages lazily, so enter the home tab first.
      await tester.tap(find.text('Home'));
      await pump();
      final homePresent = find.byType(HomePage).evaluate().isNotEmpty;
      record('HOME homePagePresent=$homePresent tabs='
          '${find.byType(HomePage).evaluate().length}');
      expect(homePresent, true, reason: 'the app must render the home page');
      final homeVm = Provider.of<HomeViewModel>(
          tester.element(find.byType(HomePage)), listen: false);
      final syncVm = Provider.of<SyncViewModel>(
          tester.element(find.byType(HomePage)), listen: false);
      record('HOME probe content=${homeVm.content.map((o) => o.name).toList()} '
          'folderConfigured=${homeVm.folderConfigured} '
          'localSyncSupported=${syncVm.localSyncSupported} '
          'syncFolderIsDefault=${syncVm.syncFolderIsDefault} '
          'syncFolder=${syncVm.syncFolder}');
      final rendered = tester
          .widgetList(find.byType(Text))
          .whereType<Text>()
          .map((t) => t.data)
          .where((s) => s != null && s.isNotEmpty)
          .take(30)
          .toList();
      record('HOME rendered: $rendered');
      expect(find.byType(FirstRunFolderCard), findsOneWidget,
          reason: 'the first-run card must show on a fresh install');
      expect(find.text('Choose your music folder'), findsOneWidget,
          reason: 'the card must ask for the music folder');
      record('CARD first-run folder card is on home');

      // 4. The user taps the card. The platform's folder picker opens as a
      // native activity; the run script drives it (uiautomator) while this
      // test polls the app's own state for the result.
      await tester.tap(find.text('Choose folder'));
      record('TAP "Choose folder" sent, waiting for the picker result');
      final tree = await poll(
          () => keyValue.loadString('sync.download.dir'),
          (v) => v != null && v.startsWith('content://'),
          seconds: 240);
      record('PICKED stored folder=$tree library-folder=${local.folder}');
      expect(tree != null && tree.startsWith('content://'), true,
          reason: 'the folder chosen in the picker must be stored as its tree URI');

      // 5. The picked folder indexes itself through the app's own scan.
      final rows = await poll(
          () => db
              .customSelect(
                "SELECT uuid, title, album, album_artist FROM local_songs "
                    "WHERE state = 'indexed'",
              )
              .get(),
          (r) => r.length == 18,
          seconds: 120);
      final albumKeys = {
        for (final r in rows)
          '${r.read<String?>('album')} / ${r.read<String?>('album_artist')}'
      };
      record('INDEX rows=${rows.length} album groups=${albumKeys.length} '
          '$albumKeys');
      expect(rows.length, 18,
          reason: 'the picked folder must index all 18 readable fixture songs');
      expect(albumKeys.length, 4,
          reason: 'the index must group the 4 fixture albums');

      // 6. The card is gone once a folder is configured.
      await pump();
      expect(find.byType(FirstRunFolderCard), findsNothing,
          reason: 'the card must disappear once a folder is chosen');
      record('CARD gone after the folder was configured');

      // 7. Home renders the local library.
      final homeAlbums = <String>{};
      final homeOk = await waitFor(() {
        for (final a in _albums) {
          if (find.textContaining(a, findRichText: true).evaluate().isNotEmpty) {
            homeAlbums.add(a);
          }
        }
        return homeAlbums.isNotEmpty;
      }, seconds: 60);
      record('HOME local content: ${homeOk ? 'visible' : 'NOT visible'} '
          'albums=${homeAlbums.toList()}');
      expect(homeOk, true,
          reason: 'home must show the library of the picked folder');

      // 8. The browse tab lists the whole library.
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
          reason: 'the browse album list must show all 4 albums');

      // 9. Album detail renders from the index.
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
          reason: 'album detail must render all 5 tracks');

      // 10. Play a track from the picked folder: the player resolves the
      // indexed file and playback advances.
      final playback = Provider.of<PlaybackManager>(
          tester.element(find.byType(AlbumPage)),
          listen: false);
      await tester.tap(find.text('Alpha'));
      final playing = await waitFor(() => playback.player.playingLocalFile,
          seconds: 45);
      final currentId = playback.queue.current.value?.id;
      final localPath = currentId == null ? null : await local.localPathFor(currentId);
      record('PLAY request: current=$currentId local-file=$localPath');
      expect(playing, true, reason: 'the player must play the file from the folder');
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

      // 11. Leave the player stopped so the device is clean, and drain the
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
    timeout: const Timeout(Duration(minutes: 12)),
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
