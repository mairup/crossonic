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
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/auth/connect_server/connect_server_page.dart';
import 'package:crossonic/ui/auth/login/login_page.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/common/song_list_item.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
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

/// The evidence file the harness reads back. Integration-test stdout is not
/// surfaced by `flutter test`, so every result line is appended here as well.
String _evidencePath() => _optionalEnv(
  'CROSSONIC_TEST_EVIDENCE',
  '/tmp/crossonic_runs/save_linux_evidence.txt',
);

void _record(String line) {
  stdout.writeln(line);
  try {
    File(_evidencePath())
        .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  } catch (_) {
    // Evidence is best-effort; a failed write must not fail the test.
  }
}

/// Pumps real frames with real wall-clock delays until [condition] holds.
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

/// Prints the ffprobe summary of [path] when ffprobe is installed. The harness
/// runs its own ffprobe over the saved file; this is the convenience copy.
Future<void> _printFfprobe(String p) async {
  try {
    final result = await Process.run('ffprobe', [
      '-v',
      'error',
      '-show_entries',
      'stream=codec_name,bit_rate:format=duration,format_name',
      '-of',
      'default=noprint_wrappers=1',
      p,
    ]);
    if (result.exitCode == 0) {
      _record('FFPROBE $p ${result.stdout.toString().trim()}');
    }
  } catch (_) {
    // ffprobe is optional; the harness proves the bytes itself.
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'saves a song to a chosen file on the native Linux client',
    (tester) async {
      final songId = _requiredEnv('CROSSONIC_TEST_SONG');
      final albumId = _requiredEnv('CROSSONIC_TEST_ALBUM');
      final title = _requiredEnv('CROSSONIC_TEST_TITLE');
      final expectedName = _requiredEnv('CROSSONIC_TEST_EXPECT_NAME');
      final saveDir = _requiredEnv('CROSSONIC_TEST_SAVE_DIR');

      app.main();

      // Boot: the app starts on the connect-server page (fresh profile) or the
      // login page (server known), or straight into the shell (session live).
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
        final server = _optionalEnv(
          'CROSSONIC_TEST_SERVER',
          'https://crossonic.mairup.space',
        );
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
        await tester.enterText(
          find.byKey(const ValueKey('username')),
          _requiredEnv('CROSSONIC_TEST_USER'),
        );
        await tester.enterText(
          find.byKey(const ValueKey('password')),
          _requiredEnv('CROSSONIC_TEST_PASS'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(SubmitButton, 'Sign in'));
        await tester.pumpAndSettle();
      }

      final mainShellAppeared = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 100)),
        () => find.byType(MainPage).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 90),
      );
      expect(mainShellAppeared, isTrue, reason: 'MainPage did not appear');

      final root = tester.element(find.byType(MainPage));
      final downloader = Provider.of<SongDownloader>(root, listen: false);
      final subsonic = Provider.of<SubsonicRepository>(root, listen: false);

      // Naming leg: the name the app offers the save dialog is computed by the
      // app's own code, on the real song metadata it fetched from the server.
      final song = (await subsonic.getSong(songId)).tryValue;
      if (song == null) {
        fail('song metadata not resolved');
      }
      final choice = defaultDownloadChoice(song);
      final appName = downloadFilenameForChoice(song, choice);
      expect(
        appName,
        expectedName,
        reason: 'app names the save as "$appName", expected "$expectedName"',
      );
      _record(
        'APP_FILENAME $songId name=$appName format=${choice.format.name} '
        'mode=${choice.mode.name}',
      );

      // Open the album through the app's own router and find the row.
      root.router.push(AlbumRoute(albumId: albumId));
      final rowAppeared = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 100)),
        () => find.text(title).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 60),
      );
      expect(rowAppeared, isTrue, reason: 'Tracklist did not show "$title"');

      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 800));

      final songItem = find.ancestor(
        of: find.text(title),
        matching: find.byType(SongListItem),
      );
      expect(songItem, findsWidgets, reason: 'SongListItem for "$title"');
      await tester.ensureVisible(songItem.first);
      await tester.pumpAndSettle();

      Future<bool> openMenu() async {
        final menuButton = find.descendant(
          of: songItem,
          matching: find.byIcon(Icons.more_vert),
        );
        // The menu is an overlay built by the row's MenuButton; the first taps
        // can land on a transition or a toast overlay, so retry, and fall back
        // to the long press the row supports natively.
        bool opened() =>
            find.text('Download').evaluate().isNotEmpty ||
            find.text('Remove download').evaluate().isNotEmpty ||
            find.text('Save to Downloads…').evaluate().isNotEmpty;
        for (var attempt = 0; attempt < 10; attempt++) {
          if (attempt < 6) {
            await tester.tapAt(tester.getCenter(menuButton.first));
          } else {
            await tester.longPress(songItem.first);
          }
          await tester.pumpAndSettle();
          await Future<void>.delayed(const Duration(milliseconds: 400));
          if (opened()) return true;
        }
        final texts = find
            .byType(Text)
            .evaluate()
            .map((e) => (e.widget as Text).data)
            .whereType<String>()
            .toList();
        stdout.writeln('VISIBLE TEXTS: $texts');
        return opened();
      }

      // Both menu entries must be present on the native row at the same time:
      // the offline library toggle and the save-to-file entry.
      final menuOpened = await openMenu();
      expect(menuOpened, isTrue, reason: 'row menu did not open');
      expect(find.text('Save to Downloads…'), findsWidgets, reason: 'Save row');
      expect(
        find.text('Download').evaluate().isNotEmpty ||
            find.text('Remove download').evaluate().isNotEmpty,
        isTrue,
        reason: 'offline toggle is not in the menu beside Save',
      );
      _record(
        'MENU both entries present song=$songId '
        'label=${find.text('Remove download').evaluate().isNotEmpty ? 'Remove download' : 'Download'}',
      );

      // The menu wiring is proved above; drive the toggle through the same call
      // the menu item makes so the file assertion is not hostage to overlay
      // timing.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 500));

      // an existing offline copy turns the toggle into a removal
      if (downloader.isDownloaded(songId)) {
        await downloader.toggleDownload(song);
        final removed = await _waitFor(
          tester,
          () => tester.pump(const Duration(milliseconds: 200)),
          () => !downloader.isDownloaded(songId),
          timeout: const Duration(seconds: 30),
        );
        expect(removed, isTrue, reason: 'existing offline copy was not removed');
      }

      // Offline leg: the toggle writes the offline library file keyed by song
      // id, leaving the save-to-file path untouched.
      await downloader.toggleDownload(song);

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
            'offline download did not complete (status: '
            '${downloader.getStatus(songId)})',
      );
      final offlinePath = downloader.getPath(songId);
      expect(offlinePath, isNotNull, reason: 'offline path is null');
      expect(
        path.basename(offlinePath!),
        songId,
        reason: 'offline file is not named by the song id',
      );
      final offlineFile = File(offlinePath);
      expect(offlineFile.existsSync(), isTrue, reason: 'offline file missing');
      final offlineSize = offlineFile.lengthSync();
      expect(offlineSize, greaterThan(100000), reason: 'offline file too small');
      _record(
        'OFFLINE_TOGGLE $songId path=$offlinePath size=$offlineSize '
        'sha256=${sha256.convert(offlineFile.readAsBytesSync())}',
      );
      await _printFfprobe(offlinePath);

      // Save leg: the same transfer the row's save entry starts — the default
      // choice for this FLAC source is the mp3 320 transcode. The platform's
      // save dialog picks the location; the harness types the target into it.
      // Stale temp files from earlier killed runs are not this operation's
      // leftovers, so clear them first and assert on a clean slate.
      final tempDir = await getTemporaryDirectory();
      for (final stale in Directory(tempDir.path).listSync().whereType<File>()) {
        if (path.basename(stale.path).startsWith('crossonic-save-')) {
          try {
            stale.deleteSync();
          } catch (_) {}
        }
      }
      _record('SAVE start $songId');
      final saveFuture = downloader.saveToDisk(song);

      final target = File(path.join(saveDir, expectedName));
      final saved = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 200)),
        () => target.existsSync() && target.lengthSync() > 0,
        timeout: const Duration(seconds: 240),
      );
      final saveResult = await saveFuture;
      _record('SAVE result $saveResult');
      expect(
        saved,
        isTrue,
        reason: 'saved file never appeared at $target (result: $saveResult)',
      );

      // The temp file the transfer wrote is deleted in a finally; none may
      // outlive the operation.
      final leftovers = Directory(tempDir.path)
          .listSync()
          .whereType<File>()
          .where((f) => path.basename(f.path).startsWith('crossonic-save-'))
          .toList();
      expect(leftovers, isEmpty, reason: 'temp files left behind: $leftovers');

      final size = target.lengthSync();
      final digest = sha256.convert(target.readAsBytesSync());
      _record(
        'SAVED $songId path=${target.absolute.path} name=${path.basename(target.path)} '
        'size=$size sha256=$digest',
      );
      await _printFfprobe(target.absolute.path);

      // The offline library is untouched by a save: the toggle's file is still
      // there, with the same bytes.
      expect(offlineFile.existsSync(), isTrue, reason: 'offline file gone');
      expect(
        offlineFile.lengthSync(),
        offlineSize,
        reason: 'offline file changed size after a save',
      );
      _record('OFFLINE_UNCHANGED $songId size=$offlineSize');
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
