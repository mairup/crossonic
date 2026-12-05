/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/ui/home/home_page.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockHomeViewModel extends Mock implements HomeViewModel {}

class MockSyncViewModel extends Mock implements SyncViewModel {}

void main() {
  late MockHomeViewModel home;
  late MockSyncViewModel sync;
  late StreamController<bool> refreshController;

  setUp(() {
    home = MockHomeViewModel();
    sync = MockSyncViewModel();
    refreshController = StreamController<bool>.broadcast();

    when(() => home.content).thenReturn([]);
    when(() => home.refreshStream).thenAnswer((_) => refreshController.stream);
    when(() => home.seed).thenReturn(null);
    when(() => sync.localSyncSupported).thenReturn(true);
    when(() => sync.syncFolderIsDefault).thenReturn(true);
    when(() => sync.busy).thenReturn(false);
    when(() => sync.pickFolder())
        .thenAnswer((_) async => const Result.ok(false));
  });

  tearDown(() async {
    await refreshController.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    required bool folderConfigured,
  }) async {
    when(() => home.folderConfigured).thenReturn(folderConfigured);
    // the page keys the card off showFirstRunFolderCard: shown where a folder
    // can be picked and none is configured yet
    when(() => home.showFirstRunFolderCard).thenReturn(!folderConfigured);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SyncViewModel>.value(value: sync),
          ChangeNotifierProvider<HomeViewModel>.value(value: home),
        ],
        child: const MaterialApp(home: Scaffold(body: HomePage())),
      ),
    );
  }

  testWidgets('a fresh install shows the first-run card on home', (
    tester,
  ) async {
    await pump(tester, folderConfigured: false);

    expect(find.text("Choose your music folder"), findsOneWidget);
    expect(find.text("Choose folder"), findsOneWidget);
  });

  testWidgets('the card is gone once a folder is configured', (tester) async {
    await pump(tester, folderConfigured: true);

    expect(find.text("Choose your music folder"), findsNothing);
    expect(find.text("Choose folder"), findsNothing);
  });

  testWidgets('the card asks the sync viewmodel to pick a folder', (
    tester,
  ) async {
    await pump(tester, folderConfigured: false);

    await tester.tap(find.text("Choose folder"));

    verify(() => sync.pickFolder()).called(1);
  });

  testWidgets('pulling the empty home refreshes every source', (tester) async {
    when(() => home.refreshAll())
        .thenAnswer((_) async => (sections: 0, local: null, retried: 0, servers: 0));
    when(() => home.refreshing).thenReturn(false);
    await pump(tester, folderConfigured: true);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pumpAndSettle();

    verify(() => home.refreshAll()).called(1);
  });
  testWidgets('a picked folder reports the scan', (tester) async {
    when(() => sync.pickFolder()).thenAnswer((_) async => const Result.ok(true));
    await pump(tester, folderConfigured: false);

    await tester.tap(find.text("Choose folder"));
    await tester.pumpAndSettle();

    expect(find.text("Scanning folder…"), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('closing the picker without a choice says nothing', (
    tester,
  ) async {
    when(() => sync.pickFolder())
        .thenAnswer((_) async => const Result.ok(false));
    await pump(tester, folderConfigured: false);

    await tester.tap(find.text("Choose folder"));
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a failing picker reports the failure', (tester) async {
    when(() => sync.pickFolder()).thenAnswer(
      (_) async => const Result.error(AppException("Folder is not readable")),
    );
    await pump(tester, folderConfigured: false);

    await tester.tap(find.text("Choose folder"));
    await tester.pumpAndSettle();

    expect(find.text("Folder is not readable"), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

}
