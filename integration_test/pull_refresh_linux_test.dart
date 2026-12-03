/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/ui/auth/login/login_page.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/home/home_page.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// The native Linux desktop proof for the pull-to-refresh gesture: with a real
/// server signed in and a real folder configured, one drag on the home page
/// reloads the server sections, rescans the local folder (a file dropped in
/// from outside the app is indexed) and runs the download retry, and the
/// gesture completes only when every one of them settled. A resume of the app
/// then picks up another outside change, and a resume without a change does
/// not reload the home.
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

String _musicDir() => _requiredEnv('CROSSONIC_TEST_MUSIC_DIR');

String _evidencePath() => _optionalEnv(
  'CROSSONIC_TEST_EVIDENCE',
  '/tmp/crossonic_linux_pull_refresh_evidence.txt',
);

/// Integration-test stdout is not surfaced by the runner, so every result line
/// is also appended to the evidence file the harness reads back.
void _record(String line) {
  stdout.writeln(line);
  try {
    File(_evidencePath()).writeAsStringSync(
      '$line\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {
    // Evidence is best-effort; a failed write must not fail the test.
  }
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Linux desktop: one pull refreshes the server, the folder and downloads',
    (tester) async {
      final musicDir = _musicDir();
      final folder = Directory(musicDir);
      _record('RUN fresh Linux desktop pull-to-refresh proof, folder $musicDir');
      expect(folder.existsSync(), true, reason: 'the fixture folder is missing');

      Future<void> pump() => tester.pump(const Duration(milliseconds: 250));
      Future<bool> waitFor(bool Function() condition, {int seconds = 30}) =>
          _waitFor(
            tester,
            pump,
            condition,
            timeout: Duration(seconds: seconds),
          );

      app.main();

      // 1. Sign in to the real server: the home sections need one. The app
      // opens on home with no server (the local source is registry entry #1),
      // so the server is registered through the repository call the connect
      // page ends in; the guard then shows the login page, which is driven
      // through its own fields.
      final server = _optionalEnv(
        'CROSSONIC_TEST_SERVER',
        'https://crossonic.mairup.space',
      );
      final user = _requiredEnv('CROSSONIC_TEST_USER');
      final pass = _requiredEnv('CROSSONIC_TEST_PASS');

      expect(
        await waitFor(
          () => find.byType(MainPage).evaluate().isNotEmpty,
          seconds: 90,
        ),
        true,
        reason: 'the app must open on the main shell',
      );

      final auth = Provider.of<AuthRepository>(
        tester.element(find.byType(MainPage)),
        listen: false,
      );
      final connected = await auth.connect(Uri.parse(server));
      _record('CONNECT $server -> $connected');
      expect(connected is Ok, true, reason: 'the server must register');

      // the auth guard replaces the whole stack with the login page once a
      // server is registered and not signed in, so the login goes through that
      // page, exactly as a user does it
      expect(
        await waitFor(() => find.byType(LoginPage).evaluate().isNotEmpty),
        true,
        reason: 'the login page must appear once the server is registered',
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('username')), user);
      await tester.enterText(find.byKey(const ValueKey('password')), pass);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SubmitButton, 'Sign in'));
      await tester.pumpAndSettle();

      expect(
        await waitFor(() => auth.isAuthenticated, seconds: 60),
        true,
        reason: 'the server login must succeed',
      );
      expect(
        await waitFor(
          () => find.byType(MainPage).evaluate().isNotEmpty,
          seconds: 60,
        ),
        true,
        reason: 'the main shell must come back after signing in',
      );

      final mainCtx = tester.element(find.byType(MainPage));
      final downloader = Provider.of<SongDownloader>(mainCtx, listen: false);
      final library = Provider.of<LocalLibrarySource>(mainCtx, listen: false);
      final db = Provider.of<Database>(mainCtx, listen: false);

      final servers = auth.servers.where((s) => !s.isLocal).toList();
      _record(
        'SIGNED IN servers=${servers.map((s) => s.uri).toList()} '
        'active=${auth.activeServerId}',
      );
      expect(
        servers.isNotEmpty,
        true,
        reason: 'the proof needs a real server signed in',
      );

      // 2. The folder the gesture must rescan. The GTK picker itself is proven
      // by the local-folder card; this proof is about the gesture, so the
      // setting is applied through the same call the picker ends in.
      final applied = await downloader.setSyncFolder(musicDir);
      _record('FOLDER applied=$applied folder=${library.folder}');
      expect(
        await waitFor(
          () => library.folder != null && p.equals(library.folder!, musicDir),
          seconds: 30,
        ),
        true,
        reason: 'the picked folder must reach the local library',
      );

      Future<int> indexedCount() async {
        final rows = await db
            .customSelect(
              "SELECT COUNT(*) AS n FROM local_songs WHERE state = 'indexed'",
            )
            .getSingle();
        return rows.read<int>('n');
      }

      final indexedAtStart = await _pollValue(
        indexedCount,
        (n) => n >= 18,
        seconds: 90,
      );
      _record('INDEX before the gesture: $indexedAtStart songs');
      expect(
        indexedAtStart,
        greaterThanOrEqualTo(18),
        reason: 'the configured folder must be indexed before the gesture',
      );

      // 3. Home renders the server's sections, so the gesture has some. The
      // app shell rebuilds when the server becomes active, so give the home
      // tab a moment to come back before giving up on it.
      final homeOpen = await waitFor(
        () => find.byType(HomePage).evaluate().isNotEmpty,
        seconds: 60,
      );
      if (!homeOpen) {
        final pages = tester.allWidgets
            .map((w) => w.runtimeType.toString())
            .where((name) => name.endsWith("Page"))
            .toSet();
        _record('SCREEN no home page; page widgets: $pages');
      }
      expect(homeOpen, true, reason: 'the home page must be open');
      final home = Provider.of<HomeViewModel>(
        tester.element(find.byType(HomePage)),
        listen: false,
      );
      // the sections subscribe to the refresh stream only after their first
      // load finished; give them a moment so the pull has something to await
      await Future<void>.delayed(const Duration(seconds: 5));
      await pump();
      final events = <bool>[];
      final sub = home.refreshStream.listen(events.add);

      // 4. A file appears in the folder from outside the app.
      const addedPath = 'Test Artist/First Album (2019)/02 - Added Track.mp3';
      File(p.join(musicDir, addedPath)).writeAsBytesSync(
        File(
          p.join(musicDir, 'Test Artist/First Album (2019)/01 - Opening Track.mp3'),
        ).readAsBytesSync(),
      );
      _record('OUTSIDE file written: $addedPath');

      // 5. The gesture itself: drag the home list down past the threshold.
      final scroll = find.byType(CustomScrollView);
      expect(
        scroll.evaluate().isNotEmpty,
        true,
        reason: 'the home page must render its refreshable scroll view',
      );
      // a real pull: one pointer down, a series of moves with frames between
      // them (the live binding renders between moves, which one synthetic drag
      // does not), release, and the indicator's settle frames
      final rect = tester.getRect(scroll.first);
      final gesture = await tester.startGesture(
        Offset(rect.center.dx, rect.top + 100),
      );
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await gesture.moveBy(const Offset(0, 40));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      final refreshed = await waitFor(
        () => home.lastRefreshReport != null && !home.refreshing,
        seconds: 120,
      );
      final report = home.lastRefreshReport;
      _record('GESTURE done=$refreshed sections=${report?.sections} '
        'local-indexed=${report?.local?.indexed} '
        'local-updated=${report?.local?.updated} '
        'local-removed=${report?.local?.removed} '
        'downloads-retried=${report?.retried} '
        'events=${events.length}',
      );
      expect(refreshed, true, reason: 'the pull did not complete');
      expect(home.refreshing, isFalse);
      expect(events, isNotEmpty, reason: 'the server sections must reload');
      expect(
        report!.sections,
        greaterThan(0),
        reason: 'the gesture must wait for the home sections it reloaded',
      );

      // The server leg really fetched from the signed-in server: the sections
      // were reloaded through the repository, which needs the active server.
      expect(auth.activeServerId, isNotNull);

      // The local leg indexed the file that appeared from outside.
      final addedRow = await (db.select(
        db.localSongsTable,
      )..where((t) => t.path.equals(addedPath))).getSingleOrNull();
      _record('LOCAL row for the outside file: ${addedRow?.state}');
      expect(
        addedRow,
        isNotNull,
        reason: 'the pull must index a file that appeared from outside',
      );
      expect(addedRow!.state, 'indexed');
      expect(report.local, isNotNull);
      expect(report.local!.indexed, greaterThanOrEqualTo(1));

      // Both the local scan and the retry leg ran inside the same gesture: the
      // coordinator logs its report only after every leg settled.
      final logLine = await _pollLogLine(
        db,
        "home refresh: sections=",
        seconds: 20,
      );
      _record('COORDINATOR LOG: $logLine');
      expect(logLine, isNotNull);

      // 6. Resume: another outside change is picked up on resume, and a resume
      // without one does not reload the home again.
      const addedOnResume = 'Test Artist/First Album (2019)/03 - Resumed Track.mp3';
      File(p.join(musicDir, addedOnResume)).writeAsBytesSync(
        File(
          p.join(musicDir, 'Test Artist/First Album (2019)/01 - Opening Track.mp3'),
        ).readAsBytesSync(),
      );
      final eventsBeforeResume = events.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      final resumedRow = await _pollValue(
        () => (db.select(
          db.localSongsTable,
        )..where((t) => t.path.equals(addedOnResume))).getSingleOrNull(),
        (row) => row != null && row.state == 'indexed',
        seconds: 90,
      );
      await pump();
      _record(
        'RESUME row=${resumedRow?.state} '
        'home-events=${events.length} (before $eventsBeforeResume)',
      );
      expect(
        resumedRow,
        isNotNull,
        reason: 'a resume must index a file that appeared while away',
      );

      final eventsAfterFirstResume = events.length;
      expect(
        eventsAfterFirstResume,
        greaterThan(eventsBeforeResume),
        reason: 'a resume that scanned must reload the home',
      );

      // no change: the next resume must not scan and must not reload
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(seconds: 3));
      await pump();
      _record(
        'RESUME without a change: events=${events.length} '
        '(unchanged after $eventsAfterFirstResume)',
      );
      expect(
        events.length,
        eventsAfterFirstResume,
        reason: 'a resume with no folder change must not reload the home',
      );

      await sub.cancel();
      _record('DONE pull-to-refresh proof green');
    },
  );
}

/// Polls [read] until [done] accepts its value, so a check that depends on
/// asynchronous work reports the real value instead of an arbitrary delay.
Future<T> _pollValue<T>(
  Future<T> Function() read,
  bool Function(T) done, {
  int seconds = 60,
  Duration interval = const Duration(milliseconds: 500),
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(deadline)) {
    final value = await read();
    if (done(value)) return value;
    await Future<void>.delayed(interval);
  }
  return await read();
}

/// Polls the app's own log table for a line containing [needle]. The log is
/// written through a debounced buffer, so the line lands a moment after the
/// work finished.
Future<String?> _pollLogLine(
  Database db,
  String needle, {
  int seconds = 20,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(deadline)) {
    final rows = await db
        .customSelect(
          "SELECT message FROM log_message WHERE message LIKE ? "
          "ORDER BY id DESC LIMIT 1",
          variables: [Variable.withString('%$needle%')],
        )
        .get();
    if (rows.isNotEmpty) return rows.first.read<String>('message');
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  return null;
}
