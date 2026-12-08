/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/auth/connect_server/connect_server_page.dart';
import 'package:crossonic/ui/auth/login/login_page.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

/// Card t_fbb4dc79 device proof: a folder that already holds a server's songs
/// must not be re-downloaded from scratch on the next sync. This runs the real
/// app against the real test server: it downloads one song into the sync
/// folder (which records the folder's provenance and an exact link), then
/// drops the download *record* — the state a fresh import of a previously
/// synced folder leaves behind — and re-syncs. The matcher has to recognise the
/// file already in the folder and mark the song downloaded again instead of
/// fetching it; the file's mtime and sha256 are the evidence that nothing was
/// re-downloaded.
///
/// Config (SONG / SERVER / USER / PASS / EVIDENCE):
/// - Linux runner: CROSSONIC_TEST_* environment variables.
/// - Android harness: a `resync_config.txt` (KEY=*** lines) in the app's
///   external files dir, pushed after the install recreates the data dir;
///   the test waits for it. Environment variables win when present.

/// Where evidence lines are appended; set from the config in the test body.
String _evidence = '/tmp/crossonic_resync_evidence.txt';

void _record(String line) {
  stdout.writeln(line);
  try {
    File(_evidence)
        .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  } catch (_) {
    // Evidence is best-effort; a failed write must not fail the test.
  }
}

Future<String?> _configDir() async {
  try {
    final ext = await getExternalStorageDirectory();
    if (ext != null) return ext.path;
  } catch (_) {
    // not Android, or the plugin is not up yet: fall through
  }
  try {
    return (await getApplicationSupportDirectory()).path;
  } catch (_) {
    return null;
  }
}

Map<String, String> _parseConfigFile(String? dir) {
  final config = <String, String>{};
  if (dir == null) return config;
  try {
    final file = File(p.join(dir, 'resync_config.txt'));
    if (!file.existsSync()) return config;
    for (final line in file.readAsLinesSync()) {
      final i = line.indexOf('=');
      if (i <= 0) continue;
      final value = line.substring(i + 1).trim();
      if (value.isNotEmpty) config[line.substring(0, i).trim()] = value;
    }
  } catch (_) {
    // unreadable config: treated as empty; env values still apply
  }
  return config;
}

void _applyEnv(Map<String, String> config) {
  for (final key in const ['SONG', 'SERVER', 'USER', 'PASS', 'EVIDENCE']) {
    final value = Platform.environment['CROSSONIC_TEST_$key'];
    if (value != null && value.isNotEmpty) config[key] = value;
  }
}

Future<Map<String, String>> _loadConfig() async {
  final dir = await _configDir();
  final config = _parseConfigFile(dir);
  _applyEnv(config);
  // The Android harness pushes the config after the install recreates the app
  // data dir, so wait for the file when no credentials arrived any other way.
  if (dir != null && config['USER'] == null) {
    final deadline = DateTime.now().add(const Duration(seconds: 180));
    while (config['USER'] == null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      config
        ..clear()
        ..addAll(_parseConfigFile(dir));
      _applyEnv(config);
    }
  }
  config['EVIDENCE'] ??= dir == null
      ? '/tmp/crossonic_resync_evidence.txt'
      : p.join(dir, 'resync_evidence.txt');
  return config;
}

String _required(Map<String, String> config, String key) {
  final value = config[key];
  if (value == null || value.isEmpty) {
    fail(
      'Missing test config "$key": set CROSSONIC_TEST_$key or push a '
      'resync_config.txt into the app files dir',
    );
  }
  return value;
}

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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a re-sync matches the cached song instead of re-downloading', (
    tester,
  ) async {
    final config = await _loadConfig();
    _evidence = config['EVIDENCE']!;
    final rawSongId = _required(config, 'SONG');
    final server = config['SERVER'] ?? 'https://crossonic.mairup.space';
    final user = _required(config, 'USER');
    final pass = _required(config, 'PASS');
    _record('CONFIG loaded server=$server song=$rawSongId evidence=$_evidence');

    app.main();

    // --- connect the server and sign in (same path the download test uses) --
    await _waitFor(
      tester,
      () => tester.pump(const Duration(milliseconds: 100)),
      () =>
          find.byType(ConnectServerPage).evaluate().isNotEmpty ||
          find.byType(LoginPage).evaluate().isNotEmpty ||
          find.byType(MainPage).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 90),
    );

    if (find.byType(ConnectServerPage).evaluate().isEmpty &&
        find.byType(LoginPage).evaluate().isEmpty &&
        find.byType(MainPage).evaluate().isNotEmpty) {
      final bootCtx = tester.element(find.byType(MainPage));
      bootCtx.router.push(const ConnectServerRoute());
      await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 100)),
        () => find.byType(ConnectServerPage).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 30),
      );
    }

    if (find.byType(ConnectServerPage).evaluate().isNotEmpty) {
      await tester.enterText(find.byType(FormBuilderTextField), server);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SubmitButton, 'Connect'));
      await tester.pump(const Duration(milliseconds: 100));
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

    final mainShellAppeared = await _waitFor(
      tester,
      () => tester.pump(const Duration(milliseconds: 100)),
      () => find.byType(MainPage).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 90),
    );
    expect(mainShellAppeared, isTrue, reason: 'MainPage did not appear');

    final downloader = Provider.of<SongDownloader>(
      tester.element(find.byType(MainPage)),
      listen: false,
    );
    final subsonic = Provider.of<SubsonicRepository>(
      tester.element(find.byType(MainPage)),
      listen: false,
    );

    // --- resolve the song; the downloader keys everything by the scoped id --
    final song = (await subsonic.getSong(rawSongId)).tryValue;
    expect(song, isNotNull, reason: 'song metadata not resolved');
    final songId = song!.id; // <serverId>:<rawId>
    _record('SONG $songId title=${song.title}');

    // start from a clean slate: remove any existing download of this song
    if (downloader.getStatus(songId) == DownloadStatus.downloaded) {
      await downloader.toggleDownload(song);
      final removed = await _waitFor(
        tester,
        () => tester.pump(const Duration(milliseconds: 100)),
        () => downloader.getStatus(songId) == DownloadStatus.none,
        timeout: const Duration(seconds: 30),
      );
      expect(removed, isTrue, reason: 'existing download was not removed');
    }

    // --- download the song into the sync folder -----------------------------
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
          'download did not complete (status: ${downloader.getStatus(songId)})',
    );

    // --- wait for finalize: the flat transfer becomes a layout file ---------
    // finalize writes the layout file, the exact link and the folder's
    // provenance, then records the layout path; getPath only returns a
    // subdirectory path once that has happened.
    bool isLayoutPath() {
      final dir = downloader.syncFolder;
      final path = downloader.getPath(songId);
      if (dir == null || path == null) return false;
      return path.substring(dir.length + 1).contains('/');
    }

    final finalized = await _waitFor(
      tester,
      () => tester.pump(const Duration(milliseconds: 200)),
      isLayoutPath,
      timeout: const Duration(seconds: 30),
    );
    expect(
      finalized,
      isTrue,
      reason: 'the download was not finalized into the layout',
    );

    final path = downloader.getPath(songId);
    expect(path, isNotNull, reason: 'downloaded path is null');
    final file = File(path!);
    expect(file.existsSync(), isTrue, reason: 'layout file missing');
    final size = file.lengthSync();
    final digest = sha256.convert(file.readAsBytesSync());
    final mtimeBefore = file.lastModifiedSync();
    _record(
      'DOWNLOADED $songId path=${file.absolute.path} size=$size '
      'sha256=$digest mtime=${mtimeBefore.millisecondsSinceEpoch}',
    );

    // --- drop the download record: the fresh-import state ------------------
    // The file, the exact link and the folder provenance stay; only the
    // transfer record is gone, exactly as after importing a folder that was
    // synced by an earlier run.
    await FileDownloader().database.deleteRecordWithId(songId);
    _record('RECORD DROPPED $songId (file + link + provenance kept)');

    // the matcher must now answer from the cache, not from a record
    final matched = await downloader.matchCachedSongs({songId}, const {});
    _record('MATCHER matched=$matched for $songId after record drop');
    expect(matched, 1, reason: 'the matcher did not match the cached song');

    // --- the real re-sync ---------------------------------------------------
    await downloader.updateNow();
    // give a stray re-download (which must NOT happen) time to start and
    // rewrite the file, so the mtime evidence is conclusive
    await _waitFor(
      tester,
      () => tester.pump(const Duration(milliseconds: 200)),
      () =>
          downloader.getStatus(songId) == DownloadStatus.downloaded &&
          File(downloader.getPath(songId) ?? '').existsSync() &&
          File(downloader.getPath(songId) ?? '').lastModifiedSync() ==
              mtimeBefore,
      timeout: const Duration(seconds: 30),
    );
    await Future<void>.delayed(const Duration(seconds: 5));

    final status = downloader.getStatus(songId);
    final mtimeAfter = file.lastModifiedSync();
    final digestAfter = sha256.convert(file.readAsBytesSync());
    final unchanged = mtimeAfter == mtimeBefore && digestAfter == digest;
    _record(
      'RESYNC $songId status=$status '
      'mtime-unchanged=${mtimeAfter == mtimeBefore} '
      'sha256-unchanged=${digestAfter == digest} size=$size',
    );

    expect(
      status,
      DownloadStatus.downloaded,
      reason: 'the song was not kept downloaded across the re-sync',
    );
    expect(
      unchanged,
      isTrue,
      reason: 'the file was rewritten: the re-sync re-downloaded it',
    );
    _record('PASS re-sync matched the cached song, zero re-downloads');
  });
}