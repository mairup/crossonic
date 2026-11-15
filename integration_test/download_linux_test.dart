/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:crypto/crypto.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/auth/connect_server/connect_server_page.dart';
import 'package:crossonic/ui/auth/login/login_page.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/common/song_list_item.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Reads a required environment variable or fails the test with a clear
/// message, so a missing CROSSONIC_TEST_* value never looks like a timeout.
String _requiredEnv(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    fail('Missing required environment variable: $name');
  }
  return value;
}

String _optionalEnv(String name, String fallback) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) return fallback;
  return value;
}

/// Resolves the evidence file path the harness reads back. Integration-test
/// stdout is not surfaced, so every result line is also appended here.
String _evidencePath() => _optionalEnv(
  'CROSSONIC_TEST_EVIDENCE',
  '/tmp/crossonic_linux_download_evidence.txt',
);

/// Appends one result [line] to the evidence file and echoes it to stdout.
void _record(String line) {
  stdout.writeln(line);
  try {
    File(_evidencePath())
        .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  } catch (_) {
    // Evidence is best-effort; a failed write must not fail the test.
  }
}

/// Pumps real frames with real wall-clock delays until [condition] holds or
/// the timeout passes. Integration tests run the real clock, so this drives
/// the UI forward without a fake async zone.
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

/// Prints the ffprobe summary of [path] if the tool is installed. Failures are
/// ignored: the harness runs its own ffprobe and only wants the convenience
/// output here.
Future<void> _printFfprobe(String path) async {
  try {
    final result = await Process.run('ffprobe', [
      '-v',
      'error',
      '-show_entries',
      'stream=codec_name,bit_rate,sample_rate:format=duration,format_name',
      '-of',
      'default=noprint_wrappers=1',
      path,
    ]);
    if (result.exitCode == 0) {
      stdout.writeln('FFPROBE ${result.stdout.toString().trim()}');
    }
  } catch (_) {
    // ffprobe is optional; the harness runs it itself.
  }
}

/// The media duration ffprobe reports for [path], or null when it is not
/// available. The test queues the song itself, so it needs the real length to
/// seek to the end of it.
Future<Duration?> _probeDuration(String path) async {
  try {
    final result = await Process.run('ffprobe', [
      '-v',
      'error',
      '-show_entries',
      'format=duration',
      '-of',
      'default=noprint_wrappers=1:nokey=1',
      path,
    ]);
    if (result.exitCode != 0) return null;
    final seconds = double.tryParse('${result.stdout}'.trim());
    if (seconds == null) return null;
    return Duration(milliseconds: (seconds * 1000).round());
  } catch (_) {
    return null;
  }
}

/// A queue entry for the harness. Only the fields the player and the queue read
/// are filled in; the song row itself comes from the app's database.
Song _song(String id, Duration? duration) => Song(
  id: id,
  coverId: id,
  title: 'Test song $id',
  displayArtist: 'Test artist',
  artists: const [],
  album: null,
  genres: const [],
  duration: duration,
  bpm: null,
  trackNr: null,
  discNr: null,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
);

/// Waits until the player has switched to the downloaded local file, then
/// samples the play position twice a few seconds apart and asserts it
/// advances. Prints a single PLAYING LOCAL FILE line for the harness.
Future<void> _assertLocalPlayback(
  WidgetTester tester,
  PlaybackManager playback,
  String path, {
  required String label,
}) async {
  final playing = await _waitFor(
    tester,
    () => tester.pump(const Duration(milliseconds: 200)),
    () => playback.player.playingLocalFile,
    timeout: const Duration(seconds: 60),
  );
  expect(
    playing,
    isTrue,
    reason: 'player did not switch to the downloaded file',
  );

  final pos1 = playback.player.position;
  await Future<void>.delayed(const Duration(seconds: 4));
  await tester.pump(const Duration(milliseconds: 200));
  final pos2 = playback.player.position;
  expect(
    pos2,
    greaterThan(pos1),
    reason: 'position did not advance ($pos1 -> $pos2)',
  );

  _record(
    'PLAYING LOCAL FILE $label $path '
    'pos1=${pos1.inMilliseconds} pos2=${pos2.inMilliseconds}',
  );
}

/// Stops playback so no player/equalizer animation keeps the app busy after
/// the assertions, then settles. Uses short pumps; a final pumpAndSettle is
/// safe only once nothing is animating.
Future<void> _stopPlayback(WidgetTester tester) async {
  // the control is pause (collapsed bar) or pause_circle (desktop layout)
  final pauseIcon = find.byWidgetPredicate(
    (w) => w is Icon && (w.icon == Icons.pause || w.icon == Icons.pause_circle),
  );
  if (pauseIcon.evaluate().isNotEmpty) {
    await tester.tap(pauseIcon.last);
    await tester.pump(const Duration(milliseconds: 200));
  }
  await tester.pump(const Duration(seconds: 1));
  // no pumpAndSettle: the playing indicator settles only loosely and a
  // never-settling animation would block until its timeout
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('downloads and plays a song on the native Linux client', (
    tester,
  ) async {
    final offline = Platform.environment['CROSSONIC_TEST_OFFLINE'] == '1';
    final songId = _requiredEnv('CROSSONIC_TEST_SONG');
    final title = offline ? null : _requiredEnv('CROSSONIC_TEST_TITLE');
    final albumId = offline ? null : _requiredEnv('CROSSONIC_TEST_ALBUM');

    app.main();

    if (!offline) {
      final server = _optionalEnv(
        'CROSSONIC_TEST_SERVER',
        'https://crossonic.mairup.space',
      );
      final user = _requiredEnv('CROSSONIC_TEST_USER');
      final pass = _requiredEnv('CROSSONIC_TEST_PASS');

      // Boot: the app either starts on the connect-server page (fresh install)
      // or the login page (server already known). Handle both.
      await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 100)),
        () =>
            find.byType(ConnectServerPage).evaluate().isNotEmpty ||
            find.byType(LoginPage).evaluate().isNotEmpty ||
            find.byType(MainPage).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 90),
      );

      if (find.byType(ConnectServerPage).evaluate().isNotEmpty) {
        await tester.enterText(find.byType(FormBuilderTextField), server);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(SubmitButton, 'Connect'));
        await tester.pumpAndSettle();
      }

      await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 100)),
        () =>
            find.byType(LoginPage).evaluate().isNotEmpty ||
            find.byType(MainPage).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 60),
      );

      if (find.byType(LoginPage).evaluate().isNotEmpty) {
        await tester.enterText(find.byKey(const ValueKey('username')), user);
        await tester.enterText(find.byKey(const ValueKey('password')), pass);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(SubmitButton, 'Sign in'));
        await tester.pumpAndSettle();
      }
    }

    final mainShellAppeared = await _waitFor(
      tester,
      () => tester.pump(const Duration(milliseconds: 100)),
      () => find.byType(MainPage).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 90),
    );
    expect(mainShellAppeared, isTrue, reason: 'MainPage did not appear');

    // Both legs resolve the downloader from the provider tree at the app root.
    final downloader = Provider.of<SongDownloader>(
      tester.element(find.byType(MainPage)),
      listen: false,
    );
    final playback = Provider.of<PlaybackManager>(
      tester.element(find.byType(MainPage)),
      listen: false,
    );

    if (!offline) {
      // Open the album's tracklist via the app's own router.
      final ctx = tester.element(find.byType(MainPage));
      ctx.router.push(AlbumRoute(albumId: albumId!));

      final tracklistAppeared = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 100)),
        () => find.text(title!).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 60),
      );
      expect(
        tracklistAppeared,
        isTrue,
        reason: 'Tracklist did not show "$title"',
      );

      // Let the AlbumPage push transition finish so the row is hit-testable;
      // tapping mid-transition lands on an AbsorbPointer/Overlay instead.
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 800));

      // The row that owns the title text; its menu button lives in the same
      // SongListItem subtree.
      final songItem = find.ancestor(
        of: find.text(title!),
        matching: find.byType(SongListItem),
      );
      expect(songItem, findsWidgets, reason: 'SongListItem for "$title"');

      // Scroll the row into view so its menu button has a real on-screen hit
      // box before any gesture is dispatched.
      await tester.ensureVisible(songItem.first);
      await tester.pumpAndSettle();

      Future<void> openMenu() async {
        final menuButton = find.descendant(
          of: songItem,
          matching: find.byIcon(Icons.more_vert),
        );
        // The context menu is built by the app's MenuButton as an overlay;
        // retry the tap until the row is genuinely hit-testable (the push
        // transition, a lingering AbsorbPointer or a stale layout can eat the
        // first taps). Past the first few taps it may be the menu's own close
        // animation or a toast overlay eating the gesture, so fall back to the
        // gesture the row supports natively: a long press opens the same menu.
        bool opened() =>
            find.text('Download').evaluate().isNotEmpty ||
            find.text('Remove download').evaluate().isNotEmpty;
        for (var attempt = 0; attempt < 8; attempt++) {
          if (attempt < 4) {
            await tester.tapAt(tester.getCenter(menuButton.first));
          } else {
            await tester.longPress(songItem.first);
          }
          await tester.pumpAndSettle();
          await Future<void>.delayed(const Duration(milliseconds: 400));
          if (opened()) return;
        }
        // Diagnosis: dump every visible Text so a failed open is explainable.
        final texts = find
            .byType(Text)
            .evaluate()
            .map((e) => (e.widget as Text).data)
            .whereType<String>()
            .toList();
        stdout.writeln('VISIBLE TEXTS: $texts');
      }

      // If the song is already in the offline library, remove it first so the
      // run always downloads afresh and exercises the native download path.
      if (downloader.getStatus(songId) == DownloadStatus.downloaded) {
        await openMenu();
        expect(find.text('Remove download'), findsWidgets);
        await tester.tap(find.text('Remove download').last);
        await tester.pumpAndSettle();
        final removed = await _waitFor(
          tester,
          () => tester.pump(const Duration(milliseconds: 100)),
          () => downloader.getStatus(songId) == DownloadStatus.none,
          timeout: const Duration(seconds: 30),
        );
        expect(removed, isTrue, reason: 'Existing download was not removed');
        // Let the menu close animation and any toast overlay finish before the
        // next open, or they swallow the follow-up gesture.
        await tester.pumpAndSettle();
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }

      // Download through the song's own context menu.
      await openMenu();
      expect(find.text('Download'), findsWidgets, reason: 'Download option');
      await tester.tap(find.text('Download').last);
      await tester.pumpAndSettle();

      final downloaded = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 200)),
        () => downloader.getStatus(songId) == DownloadStatus.downloaded,
        timeout: const Duration(seconds: 180),
      );
      expect(
        downloaded,
        isTrue,
        reason:
            'Download did not complete (status: '
            '${downloader.getStatus(songId)})',
      );

      final path = downloader.getPath(songId);
      expect(path, isNotNull, reason: 'Downloaded path is null');
      final file = File(path!);
      expect(file.existsSync(), isTrue, reason: 'Downloaded file missing');
      final size = file.lengthSync();
      expect(size, greaterThan(100000), reason: 'Downloaded file too small');

      final digest = sha256.convert(file.readAsBytesSync());
      _record(
        'DOWNLOADED $songId path=${file.absolute.path} size=$size '
        'sha256=$digest',
      );
      await _printFfprobe(file.absolute.path);

      // Online playback leg: play the song through the normal row tap so the
      // player resolves the just-downloaded local file.
      await tester.tap(songItem.first);
      // no pumpAndSettle here: the playing-equalizer animation never settles,
      // so a settle would block until its 10 minute timeout
      await tester.pump(const Duration(milliseconds: 300));
      await _assertLocalPlayback(
        tester,
        playback,
        file.absolute.path,
        label: '',
      );
      await _stopPlayback(tester);
      return;
    }

    // Offline leg: queue a downloaded song, an entry that is NOT downloaded, a
    // second downloaded song behind it and another entry that is not downloaded
    // at the end. The server is unreachable, so the middle entries cannot be
    // opened at all; when a song ends playback has to continue with the next
    // downloaded one instead of idling on the entry that failed to open, and it
    // has to stop cleanly once nothing playable is left. The queue is written
    // through the same manager call the UI uses (playOnNextMediaChange +
    // replace); the album page would need the server.
    final secondSongId = _requiredEnv('CROSSONIC_TEST_SONG2');
    final missingSongId = _requiredEnv('CROSSONIC_TEST_MISSING');

    final firstPath = downloader.getPath(songId);
    final secondPath = downloader.getPath(secondSongId);
    expect(firstPath, isNotNull, reason: 'first song is not downloaded');
    expect(secondPath, isNotNull, reason: 'second song is not downloaded');
    expect(
      downloader.isDownloaded(missingSongId),
      isFalse,
      reason: 'the middle queue entry must not be downloaded',
    );

    final firstDuration =
        await _probeDuration(firstPath!) ?? const Duration(seconds: 200);
    final secondDuration =
        await _probeDuration(secondPath!) ?? const Duration(seconds: 200);
    _record(
      'OFFLINE QUEUE $songId(downloaded) $missingSongId(missing) '
      '$secondSongId(downloaded) firstDuration=$firstDuration',
    );

    // Uncaught asynchronous errors reach FlutterError.onError; the app runs on
    // the real event loop here, so record them and keep the binding's own
    // handler in place. Restored before the test body ends: the binding fails
    // the test if it still finds its handler replaced.
    final uncaught = <String>[];
    final defaultOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      uncaught.add('${details.exception}');
      defaultOnError?.call(details);
    };

    try {
      playback.player.playOnNextMediaChange();
      await playback.queue.replace([
        _song(songId, firstDuration),
        _song(missingSongId, null),
        _song(secondSongId, secondDuration),
        // nothing playable behind the second downloaded song: the queue has to
        // run off its end and stop instead of waiting for an entry it cannot
        // open
        _song(missingSongId, null),
      ], 0);

      var started = false;
      for (var attempt = 0; attempt < 10; attempt++) {
        await tester.pump(const Duration(milliseconds: 500));
        if (playback.queue.current.value?.id == songId) {
          started = true;
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(started, isTrue, reason: 'queue did not start on the first song');

      await _assertLocalPlayback(
        tester,
        playback,
        firstPath,
        label: '(OFFLINE)',
      );

      // Jump to the end of the first song: its successor cannot be opened, so
      // the end of the track is where the queue has to prove what it does.
      final seekTo = firstDuration - const Duration(seconds: 4);
      await playback.player.seek(seekTo);
      _record('SEEKED FIRST SONG TO $seekTo');

      final advanced = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 250)),
        () => playback.queue.current.value?.id == secondSongId,
        timeout: const Duration(seconds: 90),
      );
      _record(
        'AFTER FIRST SONG: current=${playback.queue.current.value?.id} '
        'status=${playback.player.playbackStatus.value.name} '
        'local=${playback.player.playingLocalFile} '
        'position=${playback.player.position.inMilliseconds}',
      );
      expect(
        advanced,
        isTrue,
        reason:
            'playback did not continue with the second downloaded song after '
            'the first one ended (queue is at '
            '${playback.queue.current.value?.id}, status '
            '${playback.player.playbackStatus.value.name})',
      );

      await _assertLocalPlayback(
        tester,
        playback,
        secondPath,
        label: '(OFFLINE, SECOND)',
      );

      // Behind the second downloaded song there is nothing that can be played:
      // the queue has to run off its own end and stop cleanly instead of
      // waiting for an entry that cannot be opened.
      await playback.player.seek(secondDuration - const Duration(seconds: 4));
      final stopped = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 250)),
        () => playback.player.playbackStatus.value == PlaybackStatus.stopped,
        timeout: const Duration(seconds: 90),
      );
      _record(
        'AFTER SECOND SONG: current=${playback.queue.current.value?.id} '
        'status=${playback.player.playbackStatus.value.name}',
      );
      expect(
        stopped,
        isTrue,
        reason:
            'playback did not stop at the end of the last available song '
            '(status ${playback.player.playbackStatus.value.name})',
      );

      _record('UNCAUGHT EXCEPTIONS ${uncaught.length}');
      expect(uncaught, isEmpty, reason: 'uncaught errors: $uncaught');
      await _stopPlayback(tester);
    } finally {
      FlutterError.onError = defaultOnError;
    }
  }, timeout: const Timeout(Duration(minutes: 6)));
}
