/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crossonic/data/repositories/cover/cover_image_provider.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/album/album_page.dart';
import 'package:crossonic/ui/albums/albums_page.dart';
import 'package:crossonic/ui/auth/connect_server/connect_server_page.dart';
import 'package:crossonic/ui/auth/login/login_page.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/common/cover_art.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

/// The on-device proof that a cover recovers from a missing cache file and
/// from an offline miss, using the app's own persisted log rows as evidence.
///
/// What it shows, in order:
/// 1. a server album's cover loads online: the image renders, its cache file
///    exists, and the app logged the upstream fetch (`download cover: <key>`),
/// 2. the cache file is deleted (the OS evicting it) and the image cache is
///    cleared,
/// 3. the device goes offline and the cover is requested again: the app shows
///    the placeholder AND logs a `download cover` attempt — a silent null is
///    the bug this card is about, so the attempt row is the assertion,
/// 4. the network returns: the frame arrives again with no widget rebuild, the
///    cache file is recreated, and a second `download cover` row is logged.
///
/// Harness contract (integration_test/tools/cover_recovery_android.sh drives it):
/// - `creds.env` is pushed into the app's external files dir AFTER the test
///   APK is installed, because a fresh install recreates the app's data dir;
///   the test waits for the file,
/// - phase markers are appended to `cover_phase.txt` in that dir:
///   `airplane-request` asks the harness to take the device offline,
///   `airplane-release` asks for the network back, `done` ends the run,
/// - evidence lines are appended to `cover_recovery_evidence.txt`, which the
///   harness pulls back with adb.
const _markerFile = 'cover_phase.txt';
const _evidenceFile = 'cover_recovery_evidence.txt';
const _credsFile = 'creds.env';

/// Identifies the cover widget the miss/recovery phase mounts, so its own
/// placeholder/image state is read instead of any other widget for that cover.
const _probeCoverKey = ValueKey('retry-probe-cover');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a cover evicted offline is fetched again when the network returns',
    (tester) async {
      final ext = await getExternalStorageDirectory();
      if (ext == null) {
        fail('the app has no external files dir on this device');
      }

      final evidence = File(p.join(ext.path, _evidenceFile));
      final phase = File(p.join(ext.path, _markerFile));
      try {
        evidence.writeAsStringSync('', mode: FileMode.write, flush: true);
        phase.writeAsStringSync('', mode: FileMode.write, flush: true);
      } catch (_) {}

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

      void marker(String name) {
        final line = '$name ${DateTime.now().toIso8601String()}';
        try {
          phase.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
        } catch (_) {}
        record('MARKER $line');
      }

      // The app's own view of the network: the same connectivity source the
      // cover retry bus subscribes to.
      final connectivity = Connectivity();
      var lastNetwork = 'unknown';
      connectivity.onConnectivityChanged.listen((r) {
        lastNetwork = r.map((e) => e.name).join('+');
      });
      Future<bool> isOffline() async {
        final r = await connectivity.checkConnectivity();
        lastNetwork = r.map((e) => e.name).join('+');
        return r.isEmpty || r.contains(ConnectivityResult.none);
      }

      record('RUN cover recovery proof device=$defaultTargetPlatform');

      // --- 1. boot, connect the dev server, log in -----------------------------
      app.main();
      // The app opens on home with no server registered (the route guard admits
      // every route in that state), so home is the entry point to drive from.
      final bootOk = await pumpUntil(
        tester,
        () => find.byType(MainPage).evaluate().isNotEmpty,
        seconds: 90,
      );
      expect(bootOk, true, reason: 'the app must open on home');

      final credsFile = File(p.join(ext.path, _credsFile));
      final gotCreds = await pumpUntil(
        tester,
        () => credsFile.existsSync(),
        seconds: 240,
      );
      if (!gotCreds) {
        fail('the harness never pushed ${p.join(ext.path, _credsFile)}');
      }
      final creds = {
        for (final l in credsFile.readAsLinesSync())
          if (l.contains('=')) l.substring(0, l.indexOf('=')): l
              .substring(l.indexOf('=') + 1),
      };
      final server = creds['CROSSONIC_TEST_SERVER'];
      final user = creds['CROSSONIC_TEST_USER'];
      final pass = creds['CROSSONIC_TEST_PASS'];
      if (server == null || user == null || pass == null) {
        fail('creds.env is missing server/user/pass');
      }
      record('CREDS server=$server user=$user (pass kept out of evidence)');

      // Re-fetch the shell element on each use: navigation disposes the element
      // captured earlier, and a deactivated element cannot be used for provider
      // lookups.
      Element root() => tester.element(find.byType(MainPage));
      root().router.push(const ConnectServerRoute());
      final connectOk = await pumpUntil(
        tester,
        () => find.byType(ConnectServerPage).evaluate().isNotEmpty,
        seconds: 30,
      );
      expect(connectOk, true, reason: 'the connect-server page must open');
      await tester.enterText(
          find.widgetWithText(FormBuilderTextField, 'Server URL'), server);
      await tester.tap(find.widgetWithText(SubmitButton, 'Connect'));
      final loginOk = await pumpUntil(
        tester,
        () => find.byType(LoginPage).evaluate().isNotEmpty,
        seconds: 60,
      );
      expect(loginOk, true,
          reason: 'registering the server must lead to the login page');
      await tester.enterText(find.byKey(const ValueKey('username')), user);
      await tester.enterText(find.byKey(const ValueKey('password')), pass);
      await tester.tap(find.widgetWithText(SubmitButton, 'Sign in'));
      final homeOk = await pumpUntil(
        tester,
        () => find.byType(MainPage).evaluate().isNotEmpty,
        seconds: 60,
      );
      expect(homeOk, true, reason: 'the login must reach the app');

      // Trace level on the app's own settings: `download cover` is a trace line,
      // so the app must be told to keep it before any cover is requested.
      Provider.of<SettingsRepository>(root(), listen: false)
          .logging
          .level = Level.trace;
      record('LOG level set to trace');
      final cover = Provider.of<CoverRepository>(root(), listen: false);

      // --- 2. pick a server album with a cover, in the page's own order -------
      final subsonic = Provider.of<SubsonicRepository>(root(), listen: false);
      final picked = await subsonic.getAlbums(AlbumsSortMode.alphabetical, 20);
      final albums =
          (picked.tryValue ?? const []).where((a) => a.coverId.isNotEmpty).toList();
      if (albums.isEmpty) {
        fail('the dev server offers no album with a cover');
      }
      final target = albums.first;
      record('TARGET album=${target.name} id=${target.id} '
          'cover=${target.coverId} candidates=${albums.length}');

      // Navigate through the UI: Browse -> Releases -> the album row.
      await tester.tap(find.text('Browse'));
      final browseOk = await pumpUntil(
        tester,
        () => find.text('Releases').evaluate().isNotEmpty,
        seconds: 30,
      );
      expect(browseOk, true, reason: 'the browse tab must open');
      await tester.tap(find.text('Releases'));
      final listOk = await pumpUntil(
        tester,
        () => find.byType(AlbumsPage).evaluate().isNotEmpty,
        seconds: 60,
      );
      expect(listOk, true, reason: 'the releases page must open');

      final grid = find
          .descendant(of: find.byType(AlbumsPage), matching: find.byType(Scrollable))
          .first;
      // a `.first` finder throws on an empty match, so the emptiness check uses
      // the plain finder and only the tap takes the first match
      final rows = find.textContaining(target.name, findRichText: true);
      final rowVisible = await pumpUntil(
        tester,
        () => rows.evaluate().isNotEmpty,
        seconds: 60,
      );
      if (!rowVisible) {
        // the grid is lazy: bring the row on-screen
        await tester.scrollUntilVisible(
          rows.first,
          400,
          scrollable: grid,
          maxScrolls: 40,
        );
      }
      expect(rows.evaluate().isNotEmpty, true,
          reason: 'the album row must be reachable in the releases list');
      await tester.tap(rows.first);
      final albumOk = await pumpUntil(
        tester,
        () => find.byType(AlbumPage).evaluate().isNotEmpty,
        seconds: 30,
      );
      expect(albumOk, true, reason: 'the album page must open from its row');

      // The cover widget carries the cover id; its image provider tells which
      // resolution the app asked for, which is the cache file's name.
      final resolution = await pumpUntilValue(
        tester,
        () => providerResolution(target.coverId),
        seconds: 30,
      );
      expect(resolution, isNotNull,
          reason: 'the cover widget must request an image provider');

      // --- 3. the cover loads online ------------------------------------------
      // The row is inserted before the bytes are written and flips to
      // `file_fully_written` when the download completes, and the log rows are
      // debounced into the database, so both are waited for instead of sampled.
      final rowsBeforeOnline = (await downloadRows(db(root()))).length;
      final renderedOnline = await pumpUntil(
        tester,
        () => coverState(target.coverId) == 'image',
        seconds: 60,
      );
      final onlineCacheReady = await pumpUntil(
        tester,
        () async => (await cacheState(cover, target.coverId, resolution!))
            .contains('exists=true'),
        seconds: 60,
      );
      final onlineRows =
          await pumpUntilValue(
            tester,
            () async {
              final rows = await downloadRows(db(root()));
              return rows.length > rowsBeforeOnline ? rows : null;
            },
            seconds: 60,
          ) ??
          await downloadRows(db(root()));
      final onlineCache = await cacheState(cover, target.coverId, resolution!);
      record('ONLINE rendered=$renderedOnline cacheReady=$onlineCacheReady '
          'resolution=$resolution $onlineCache '
          'rows=${onlineRows.length - rowsBeforeOnline} '
          '${_keyRows(onlineRows, target.coverId, resolution)}');
      expect(renderedOnline, true,
          reason: 'the cover must render from the server');
      expect(onlineCacheReady, true,
          reason: 'the server load must leave a readable cache file');
      expect(onlineRows.length - rowsBeforeOnline, greaterThan(0),
          reason: 'the first load must log an upstream fetch');

      // --- 4. the device goes offline ----------------------------------------
      marker('airplane-request');
      final offlineReached = await pumpUntil(tester, isOffline, seconds: 120);
      record('OFFLINE reached=$offlineReached networks=$lastNetwork '
          'at=${DateTime.now().toIso8601String()}');
      expect(offlineReached, true,
          reason: 'the harness must take the device offline');

      // --- 5. evict while offline, then request the cover from a fresh widget -
      // This is the OS evicting the cache file: the file is gone, the image
      // cache is empty, so nothing backs the cover any more.
      final deleted = await deleteCacheFile(cover, target.coverId, resolution);
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      record('EVICT deleted=$deleted '
          '${await cacheState(cover, target.coverId, resolution)}');

      // The album page cannot re-load its data offline (it shows a wifi-off
      // error), so the re-request is driven through the app's own cover widget
      // mounted over it: the same CoverArt, the same repository, the same image
      // provider and retry bus the album page uses.
      final dpr = MediaQuery.devicePixelRatioOf(
        tester.element(find.byType(AlbumPage)),
      );
      // a side that lands in the same resolution bucket the album page used
      final probeSide = (resolution * 0.9) / dpr;
      final overlay = Overlay.of(
        tester.element(find.byType(AlbumPage)),
        rootOverlay: true,
      );
      final probeEntry = OverlayEntry(
        builder: (_) => Positioned(
          left: 0,
          top: 0,
          child: CoverArt(
            key: _probeCoverKey,
            coverId: target.coverId,
            size: probeSide,
            placeholderIcon: Icons.album,
          ),
        ),
      );
      final rowsBeforeMiss = (await downloadRows(db(root()))).length;
      overlay.insert(probeEntry);
      await pump(tester);
      final probeRes =
          await pumpUntilValue(tester, probeProviderResolution, seconds: 30) ??
              resolution;
      record('PROBE widget mounted side=${probeSide.toStringAsFixed(1)} '
          'dpr=$dpr resolution=$probeRes at=${DateTime.now().toIso8601String()}');

      // The app is offline: the load attempt must be logged, the placeholder
      // must be what the user sees. Give the log persistence its debounce.
      final attemptRows = await pumpUntil(
        tester,
        () => downloadRows(db(root())).then((r) => r.length > rowsBeforeMiss),
        seconds: 60,
      );
      final placeholderShown = await pumpUntil(
        tester,
        () async => probeCoverState() == 'placeholder',
        seconds: 45,
      );
      final missRows = await downloadRows(db(root()));
      final missCache = await cacheState(cover, target.coverId, resolution);
      record('MISS attempt=$attemptRows placeholder=$placeholderShown '
          '$missCache rows=${missRows.length - rowsBeforeMiss} '
          '${_keyRows(missRows, target.coverId, probeRes)} '
          'at=${DateTime.now().toIso8601String()}');
      expect(attemptRows, true,
          reason: 'a cover with no cache file offline must ATTEMPT the fetch '
              '(a log row starting with "download cover"), not return silently');
      expect(placeholderShown, true,
          reason: 'offline with no cache file shows the placeholder');

      // --- 6. the network returns: the frame arrives with no rebuild ---------
      marker('airplane-release');
      final onlineAgain = await pumpUntil(tester, () async => !(await isOffline()),
          seconds: 120);
      record('RECONNECT reached=$onlineAgain networks=$lastNetwork '
          'at=${DateTime.now().toIso8601String()}');
      expect(onlineAgain, true, reason: 'the harness must bring the network back');

      // No navigation, no rebuild: the retry the cover widget registered on the
      // connectivity bus must bring the frame back on its own.
      final recoveredRows = await pumpUntil(
        tester,
        () => downloadRows(db(root())).then((r) => r.length > missRows.length),
        seconds: 120,
      );
      final frameBack = await pumpUntil(
        tester,
        () async => probeCoverState() == 'image',
        seconds: 120,
      );
      final rowsAfter = await downloadRows(db(root()));
      final recoveredCache = await cacheState(cover, target.coverId, resolution);
      record('RECOVERED frame=$frameBack retryRows=${rowsAfter.length - missRows.length} '
          '$recoveredCache rows=${_keyRows(rowsAfter, target.coverId, probeRes)} '
          'at=${DateTime.now().toIso8601String()}');
      expect(recoveredRows, true,
          reason: 'the retry after reconnecting must log a second fetch');
      expect(frameBack, true,
          reason: 'the cover must display again after reconnecting, '
              'without the widget being rebuilt');

      probeEntry.remove();
      marker('done');
      record('DONE cover recovery proven');
      // the runner uninstalls the app the moment the test returns, which takes
      // the evidence file with it: hold long enough for the harness to pull it
      await Future<void>.delayed(const Duration(seconds: 8));
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}

/// The app's image provider for the cover currently on screen, keyed by cover id.
int? providerResolution(String coverId) {
  for (final e in find.byType(Image).evaluate()) {
    final image = (e.widget as Image).image;
    if (image is CoverImageProvider && image.coverId == coverId) {
      return image.resolution;
    }
  }
  return null;
}

/// The resolution the mounted probe cover widget asks the repository for.
int? probeProviderResolution() {
  for (final e in find
      .descendant(of: find.byKey(_probeCoverKey), matching: find.byType(Image))
      .evaluate()) {
    final image = (e.widget as Image).image;
    if (image is CoverImageProvider) return image.resolution;
  }
  return null;
}

/// What the mounted probe cover widget shows: the image, the placeholder, or
/// nothing if it is not in the tree. Only the widget state matters here: the
/// retry must swap the frame in without the widget being rebuilt.
String probeCoverState() {
  final probe = find.byKey(_probeCoverKey);
  if (probe.evaluate().isEmpty) return 'absent';
  final icons = find.descendant(of: probe, matching: find.byType(Icon));
  return icons.evaluate().isEmpty ? 'image' : 'placeholder';
}

/// What the user sees for this cover: the image, the placeholder, or nothing.
String coverState(String coverId) {
  for (final e in find.byType(CoverArt).evaluate()) {
    final art = e.widget as CoverArt;
    if (art.coverId != coverId) continue;
    final icons = find.descendant(of: find.byWidget(art), matching: find.byType(Icon));
    return icons.evaluate().isEmpty ? 'image' : 'placeholder';
  }
  return 'absent';
}

Future<String> cacheState(
  CoverRepository cover, String coverId, int size) async {
  final info = await cover.getFileFromCache(
    CoverRepository.getKey(coverId, size),
    ignoreMemCache: true,
  );
  if (info == null) return 'file=absent';
  final f = info.file;
  final exists = await f.exists();
  return 'file=${p.basename(f.path)} exists=$exists size=${await f.length()}';
}

Future<bool> deleteCacheFile(
  CoverRepository cover, String coverId, int size) async {
  final info = await cover.getFileFromCache(
    CoverRepository.getKey(coverId, size),
    ignoreMemCache: true,
  );
  if (info == null) return false;
  await info.file.delete();
  return true;
}

/// The app's persisted log rows that record an upstream cover fetch. The rows
/// are debounced into the database, so every read happens after real time has
/// passed in the pump loops.
Future<List<List<String>>> downloadRows(Database db) async {
  // `time` and `level` are stored by drift in its own representation, so they
  // are cast in SQL and read as dynamic: a typed read of the raw column throws
  // (the time column is not an integer epoch here).
  final res = await db.customSelect(
    "SELECT CAST(time AS TEXT) AS t, CAST(level AS TEXT) AS lvl, message "
        "FROM log_message WHERE message LIKE 'download cover%' ORDER BY id ASC",
  ).get();
  return [
    for (final r in res)
      [
        r.data['t']?.toString() ?? '',
        r.data['lvl']?.toString() ?? '',
        r.data['message']?.toString() ?? '',
      ],
  ];
}

List<List<String>> _keyRows(List<List<String>> rows, String coverId, int size) {
  final key = '$coverId\t$size';
  return rows.where((r) => r[2].contains(key)).toList();
}

Database db(Element e) => Provider.of<Database>(e, listen: false);

/// Pumps the widget tree and lets real time pass between checks, so platform
/// work (image decode, file IO, the log flush) can complete.
Future<bool> pumpUntil(
  WidgetTester tester,
  FutureOr<bool> Function() condition, {
  required int seconds,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) return true;
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return await condition();
}

Future<T?> pumpUntilValue<T>(
  WidgetTester tester,
  FutureOr<T?> Function() condition, {
  required int seconds,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(deadline)) {
    final v = await condition();
    if (v != null) return v;
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return await condition();
}

Future<void> pump(WidgetTester tester) => tester.pump(const Duration(milliseconds: 200));
