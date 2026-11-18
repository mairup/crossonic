/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/ui/settings/pages/sync_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockSongDownloader extends Mock implements SongDownloader {}

/// The acceptance surface: the favorites sync toggle and the quality choice are
/// shown in the Local Synchronization page, and a change runs through to
/// [SongDownloader], which persists it and notifies the page. The downloader is
/// real (in-memory database) so the page sees the notification the real setter
/// produces.
void main() {
  late db.Database database;
  late KeyValueRepository keyValue;
  late MockSubsonicRepository subsonicRepo;
  late SongDownloader downloader;

  setUp(() async {
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    subsonicRepo = MockSubsonicRepository();
    // enabling the favorites sync fetches the starred songs first, so the
    // metadata to download exists
    when(
      () => subsonicRepo.getStarredSongs(),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
    downloader = SongDownloader(
      db: database,
      auth: MockAuthRepository(),
      subsonic: MockSubsonicService(),
      subsonicRepo: subsonicRepo,
      keyValue: keyValue,
      favorites: MockFavoritesRepository(),
    );
  });

  tearDown(() async {
    await database.close();
  });

  Future<void> pumpPage(WidgetTester tester, SongDownloader source) {
    return tester.pumpWidget(
      ChangeNotifierProvider<SongDownloader>.value(
        value: source,
        child: const MaterialApp(home: SyncPage()),
      ),
    );
  }

  Future<void> openPicker(WidgetTester tester) async {
    // the closed field shows the current label, which is not the one the test
    // is about to pick, so open the menu by its widget
    await tester.tap(find.byType(DropdownMenu<SyncQuality>));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the quality choice with both options', (tester) async {
    await pumpPage(tester, downloader);

    expect(find.text('Local Synchronization'), findsOneWidget);
    expect(find.text('Quality of synced songs'), findsOneWidget);

    await openPicker(tester);

    expect(find.text('Compressed MP3'), findsWidgets);
    expect(find.text('Best available quality'), findsWidgets);
  });

  testWidgets('picking Compressed MP3 stores the setting and updates the help',
      (tester) async {
    // start from the other option: the closed field then shows 'Best
    // available quality', so the label to tap is the menu entry alone
    await downloader.setSyncQuality(SyncQuality.best);
    await pumpPage(tester, downloader);

    await openPicker(tester);
    await tester.tap(find.text('Compressed MP3'));
    await tester.pumpAndSettle();

    expect(downloader.syncQuality, SyncQuality.compressed);
    expect(
      await keyValue.loadString(SongDownloader.syncQualityKey),
      'compressed',
    );
    expect(
      find.textContaining('transcoded by the server at up to 320 kbps'),
      findsOneWidget,
    );
  });

  testWidgets('the page shows the persisted quality, not the default', (
    tester,
  ) async {
    // the real setter is the path the settings page takes: it writes the key
    // and the in-memory state the page renders
    await downloader.setSyncQuality(SyncQuality.best);
    expect(await keyValue.loadString(SongDownloader.syncQualityKey), 'best');

    await pumpPage(tester, downloader);

    expect(find.text('Best available quality'), findsOneWidget);
    expect(find.text('Compressed MP3'), findsNothing);
  });

  testWidgets('offers the favorites sync as a toggle, off by default', (
    tester,
  ) async {
    await pumpPage(tester, downloader);

    expect(find.text('Local Synchronization'), findsOneWidget);
    expect(find.text('Keep favorite songs offline'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
  });

  testWidgets('turning the favorites sync on stores the setting', (
    tester,
  ) async {
    await pumpPage(tester, downloader);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();

    expect(downloader.downloadFavorites, isTrue);
    expect(await keyValue.loadBool(SongDownloader.favoritesDownloadKey), isTrue);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
  });

  testWidgets('turning it off asks first and a declined dialog keeps it on', (
    tester,
  ) async {
    await downloader.setFavoritesDownload(true);
    await pumpPage(tester, downloader);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();

    expect(
      find.text(
        "You won't be able to play your favorite songs offline anymore.",
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('No'));
    await tester.pumpAndSettle();

    expect(downloader.downloadFavorites, isTrue);
  });

  testWidgets('confirming the dialog turns the favorites sync off', (
    tester,
  ) async {
    await downloader.setFavoritesDownload(true);
    await pumpPage(tester, downloader);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();

    expect(downloader.downloadFavorites, isFalse);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
  });

  testWidgets('a browser shows no quality toggle', (tester) async {
    final browser = MockSongDownloader();
    when(() => browser.localSyncSupported).thenReturn(false);
    when(() => browser.syncQuality).thenReturn(SyncQuality.compressed);
    when(() => browser.downloadFavorites).thenReturn(false);

    await pumpPage(tester, browser);

    expect(find.text('Quality of synced songs'), findsNothing);
    expect(find.text('Keep favorite songs offline'), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.textContaining('no offline library'), findsOneWidget);
  });
}
