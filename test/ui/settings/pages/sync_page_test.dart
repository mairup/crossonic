/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/ui/settings/pages/sync_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockSubsonicAuth extends Mock implements SubsonicAuth {}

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
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late MockSubsonicRepository subsonicRepo;
  late SongDownloader downloader;

  setUpAll(() {
    registerFallbackValue(MockSubsonicAuth());
    registerFallbackValue(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    registerFallbackValue(<String, Iterable<String>>{});
  });

  setUp(() async {
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    subsonicRepo = MockSubsonicRepository();
    when(() => auth.con).thenReturn(
      Connection(
        baseUri: Uri.parse("http://music.example:4533"),
        auth: MockSubsonicAuth(),
        supportsPost: false,
      ),
    );
    // generateQuery passes the requested parameters through unchanged
    when(
      () => subsonic.generateQuery(
        any(),
        any(),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenAnswer(
      (i) => i.positionalArguments[0] as Map<String, Iterable<String>>,
    );
    // enabling the favorites sync fetches the starred songs first, so the
    // metadata to download exists
    when(
      () => subsonicRepo.getStarredSongs(),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
    downloader = SongDownloader(
      db: database,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: subsonicRepo,
      keyValue: keyValue,
      favorites: MockFavoritesRepository(),
    );
  });

  tearDown(() async {
    await database.close();
  });

  /// A real downloader for the settings display tests. The sync pass itself
  /// needs the platform plugin, so the tests drive the queue through
  /// [SongDownloader.taskStatusUpdate], the callback the platform reports.
  SongDownloader makeDownloader({FavoritesRepository? favorites}) =>
      SongDownloader(
        db: database,
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: subsonicRepo,
        keyValue: keyValue,
        favorites: favorites ?? MockFavoritesRepository(),
      );

  /// A song the sync can resolve a format for from its cached row, so the
  /// sync pass never asks the mock server for metadata.
  Future<void> addSong(
    String id, {
    String title = 'Song',
    String artist = 'Artist',
  }) => database.managers.songTable.create(
    (o) => o(
      id: id,
      coverId: "",
      title: title,
      displayArtist: artist,
      contentType: const Value("audio/mpeg"),
      bitRate: const Value(192),
      updated: DateTime.now(),
    ),
  );

  /// The task the platform reports for a song: the task id is the song id,
  /// as the sync builds it.
  DownloadTask taskFor(String id) =>
      DownloadTask(
        group: "song_download",
        url: "http://music.example:4533/rest/download?id=$id",
        filename: id,
        taskId: id,
      );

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

  group('background sync status', () {
    /// The acceptance path: star songs, turn the sync on, and the page must
    /// show what the background sync is doing. The sync pass itself needs the
    /// plugin, so the queueing is reported the way the platform reports it:
    /// one task status update per song.
    Future<SongDownloader> enableWith(
      WidgetTester tester,
      List<String> ids,
    ) async {
      for (final id in ids) {
        await addSong(id, title: 'Song $id', artist: 'Artist $id');
      }
      final favoritesRepository = FavoritesRepository(
        auth: auth,
        subsonic: subsonic,
        database: database,
      );
      final source = makeDownloader(favorites: favoritesRepository);
      for (final id in ids) {
        favoritesRepository.update(FavoriteType.song, id, DateTime.now());
      }
      await tester.pump();
      await pumpPage(tester, source);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      for (final id in ids) {
        source.taskStatusUpdate(
          TaskStatusUpdate(taskFor(id), TaskStatus.enqueued),
        );
      }
      await tester.pumpAndSettle();
      return source;
    }

    testWidgets('enabling the sync shows the queued work as background activity', (
      tester,
    ) async {
      await enableWith(tester, ['fav1', 'fav2']);

      expect(find.text('Background sync'), findsOneWidget);
      expect(find.text('Syncing 0 of 2 songs'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('the status names the song in flight', (tester) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      source.taskStatusUpdate(
        TaskStatusUpdate(taskFor('fav1'), TaskStatus.running),
      );
      await tester.pumpAndSettle();

      expect(find.text('Syncing 0 of 2 songs'), findsOneWidget);
      expect(find.text('Now: Song fav1 - Artist fav1'), findsOneWidget);
    });

    testWidgets('a paused queue shows the sync as paused', (tester) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      for (final id in ['fav1', 'fav2']) {
        source.taskStatusUpdate(
          TaskStatusUpdate(taskFor(id), TaskStatus.paused),
        );
      }
      await tester.pumpAndSettle();

      expect(
        find.text('Sync paused - 2 songs not downloaded yet'),
        findsOneWidget,
      );
    });

    testWidgets('the status shows the library complete when the transfers end', (
      tester,
    ) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      for (final id in ['fav1', 'fav2']) {
        source.taskStatusUpdate(
          TaskStatusUpdate(taskFor(id), TaskStatus.complete),
        );
      }
      await tester.pumpAndSettle();

      expect(find.text('All 2 songs saved offline'), findsOneWidget);
      expect(find.textContaining('Syncing'), findsNothing);
    });

    testWidgets('a failed transfer shows the failure line', (tester) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      source.taskStatusUpdate(
        TaskStatusUpdate(taskFor('fav1'), TaskStatus.failed),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('1 song failed. It will be tried again later.'),
        findsOneWidget,
      );
    });

    testWidgets('an empty library shows no status section', (tester) async {
      await pumpPage(tester, downloader);

      expect(find.text('Background sync'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  testWidgets('a browser shows no quality toggle', (tester) async {
    final browser = MockSongDownloader();
    when(() => browser.localSyncSupported).thenReturn(false);
    when(() => browser.syncQuality).thenReturn(SyncQuality.compressed);
    when(() => browser.downloadFavorites).thenReturn(false);
    when(
      () => browser.syncProgress(),
    ).thenAnswer((_) async => const SyncProgress());

    await pumpPage(tester, browser);

    expect(find.text('Quality of synced songs'), findsNothing);
    expect(find.text('Keep favorite songs offline'), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.text('Background sync'), findsNothing);
    expect(find.textContaining('no offline library'), findsOneWidget);
  });

  group('sync folder', () {
    late Directory temp;
    late String appDir;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('sync-folder-page');
      appDir = path.join(temp.path, 'app-support', 'downloaded_songs');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    /// A downloader whose plugin calls are stubbed: the folder validation, the
    /// storage and the notification are the real path, the download plugin is
    /// not loaded by a test run.
    SongDownloader makeFolderDownloader() => SongDownloader(
      db: database,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: subsonicRepo,
      keyValue: keyValue,
      favorites: MockFavoritesRepository(),
      defaultDir: () async => appDir,
      cancelGroup: () async {},
      syncPass: () {},
    );

    /// The path the user is typing, applied through the page's own control.
    /// The page scrolls, so the button is brought into view before it is tapped,
    /// and the write the tap starts is settled before the test looks at the
    /// result.
    Future<void> applyPath(WidgetTester tester, String value) async {
      await tester.enterText(find.byType(FormBuilderTextField), value);
      await tester.pump();
      await tester.ensureVisible(find.text('Apply'));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
    }

    testWidgets("the folder section shows the app's own folder and the field", (
      tester,
    ) async {
      await pumpPage(tester, makeFolderDownloader());

      expect(find.text('Sync folder'), findsOneWidget);
      expect(
        find.text("Synced songs are stored in the app's own folder."),
        findsOneWidget,
      );
      expect(find.byType(FormBuilderTextField), findsOneWidget);
      expect(find.text('Use default location'), findsNothing);
    });

    testWidgets('applying a folder stores the setting and shows the new path', (
      tester,
    ) async {
      final folder = path.join(temp.path, 'music-sync');
      final source = makeFolderDownloader();
      await source.resolveSyncFolder();
      await pumpPage(tester, source);

      await applyPath(tester, folder);
      await tester.pumpAndSettle();

      expect(source.syncFolder, folder);
      expect(
        await keyValue.loadString(SongDownloader.syncFolderKey),
        folder,
        reason: 'the setting is stored, so a restart comes back to the folder',
      );
      expect(find.textContaining('Synced songs are stored in:'), findsOneWidget);
      expect(find.text('Use default location'), findsOneWidget);
    });

    testWidgets('the field is prefilled with the folder the app uses', (
      tester,
    ) async {
      final folder = path.join(temp.path, 'music-sync');
      final source = makeFolderDownloader();
      await source.resolveSyncFolder();
      await source.setSyncFolder(folder);
      await pumpPage(tester, source);

      expect(
        tester.widget<FormBuilderTextField>(find.byType(FormBuilderTextField)).initialValue,
        folder,
      );
    });

    testWidgets('a relative path is refused before anything is stored', (
      tester,
    ) async {
      final source = makeFolderDownloader();
      await source.resolveSyncFolder();
      await pumpPage(tester, source);

      await applyPath(tester, 'music/sync');

      expect(find.text('Enter a full path'), findsOneWidget);
      expect(source.syncFolder, appDir);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
    });

    testWidgets('a folder that cannot be written reports the failure', (
      tester,
    ) async {
      final target = Directory(path.join(temp.path, 'read-only'));
      // the widget test runs in a fake clock, so the setup must be synchronous
      target.createSync();
      Process.runSync('chmod', ['500', target.path]);
      final source = makeFolderDownloader();
      await source.resolveSyncFolder();
      await pumpPage(tester, source);

      await applyPath(tester, target.path);

      // the path is refused, so the app keeps using the folder it had
      await tester.pumpAndSettle();
      expect(find.textContaining('Cannot write'), findsOneWidget);
      expect(source.syncFolder, appDir);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
    });

    testWidgets("the reset moves the library back to the app's own folder", (
      tester,
    ) async {
      final folder = path.join(temp.path, 'music-sync');
      final source = makeFolderDownloader();
      await source.resolveSyncFolder();
      await source.setSyncFolder(folder);
      await pumpPage(tester, source);

      await tester.ensureVisible(find.text('Use default location'));
      await tester.tap(find.text('Use default location'));
      await tester.pumpAndSettle();

      expect(source.syncFolderIsDefault, isTrue);
      expect(source.syncFolder, appDir);
      expect(await keyValue.loadString(SongDownloader.syncFolderKey), isNull);
      expect(find.text('Use default location'), findsNothing);
    });
  });
}
