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
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/ui/settings/pages/sync_page.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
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

class FakeSyncFolderSafClient extends Fake implements SyncFolderSafClient {
  final Set<String> validTrees = {};

  @override
  Future<Result<void>> validateTreeUri(String treeUri) async {
    if (validTrees.contains(treeUri)) {
      return const Result.ok(null);
    }
    return const Result.error(AppException('Cannot access folder'));
  }

  @override
  Future<Map<String, String>> listChildren(String treeUri) async => const {};

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async => const [];
}

/// The acceptance surface: the favorites sync toggle, quality segments, folder
/// picker, and top-right reset action in the Local Synchronization page.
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
    // the sync server picker reads the registry; these tests do not exercise
    // it, so an empty one keeps the dropdown on "None — files stay custom"
    when(() => auth.servers).thenReturn([]);
    when(
      () => subsonic.generateQuery(
        any(),
        any(),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenAnswer(
      (i) => i.positionalArguments[0] as Map<String, Iterable<String>>,
    );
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

  SongDownloader makeDownloader({FavoritesRepository? favorites}) =>
      SongDownloader(
        db: database,
        auth: auth,
        subsonic: subsonic,
        subsonicRepo: subsonicRepo,
        keyValue: keyValue,
        favorites: favorites ?? MockFavoritesRepository(),
      );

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

  DownloadTask taskFor(String id) => DownloadTask(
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

  testWidgets('shows Original and Compressed quality segments', (tester) async {
    await pumpPage(tester, downloader);

    expect(find.text('Local Synchronization'), findsOneWidget);
    expect(find.byType(SegmentedButton<SyncQuality>), findsOneWidget);
    expect(find.text('Original'), findsOneWidget);
    expect(find.text('Compressed'), findsOneWidget);
    expect(find.textContaining('transcoded by the server'), findsNothing);
    expect(find.textContaining('FLAC stays lossless'), findsNothing);
  });

  testWidgets('selecting Original or Compressed stores the quality setting',
      (tester) async {
    await pumpPage(tester, downloader);
    expect(downloader.syncQuality, SyncQuality.compressed);

    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();

    expect(downloader.syncQuality, SyncQuality.best);
    expect(await keyValue.loadString(SongDownloader.syncQualityKey), 'best');

    await tester.tap(find.text('Compressed'));
    await tester.pumpAndSettle();

    expect(downloader.syncQuality, SyncQuality.compressed);
    expect(
      await keyValue.loadString(SongDownloader.syncQualityKey),
      'compressed',
    );
  });

  testWidgets('the page shows the persisted quality, not the default', (
    tester,
  ) async {
    await downloader.setSyncQuality(SyncQuality.best);
    await pumpPage(tester, downloader);

    final segmented = tester.widget<SegmentedButton<SyncQuality>>(
      find.byType(SegmentedButton<SyncQuality>),
    );
    expect(segmented.selected, {SyncQuality.best});
  });

  testWidgets('offers the favorites sync as a concise toggle, off by default',
      (tester) async {
    await pumpPage(tester, downloader);

    expect(find.text('Sync favorite songs'), findsOneWidget);
    expect(
      find.textContaining('Downloads every song you star'),
      findsNothing,
    );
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

  group('sync status', () {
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

    testWidgets('enabling the sync shows concise queued status', (
      tester,
    ) async {
      await enableWith(tester, ['fav1', 'fav2']);

      expect(find.text('Sync status'), findsOneWidget);
      expect(find.text('Syncing 0 / 2'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('the status names the song in flight', (tester) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      source.taskStatusUpdate(
        TaskStatusUpdate(taskFor('fav1'), TaskStatus.running),
      );
      await tester.pumpAndSettle();

      expect(find.text('Syncing 0 / 2'), findsOneWidget);
      expect(find.text('Song fav1 - Artist fav1'), findsOneWidget);
    });

    testWidgets('a paused queue shows the sync as paused', (tester) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      for (final id in ['fav1', 'fav2']) {
        source.taskStatusUpdate(
          TaskStatusUpdate(taskFor(id), TaskStatus.paused),
        );
      }
      await tester.pumpAndSettle();

      expect(find.text('Paused (2 remaining)'), findsOneWidget);
    });

    testWidgets('the status shows the library complete when the transfers end',
        (tester) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      for (final id in ['fav1', 'fav2']) {
        source.taskStatusUpdate(
          TaskStatusUpdate(taskFor(id), TaskStatus.complete),
        );
      }
      await tester.pumpAndSettle();

      expect(find.text('2 songs synced'), findsOneWidget);
      expect(find.textContaining('Syncing'), findsNothing);
    });

    testWidgets('a failed transfer shows the failure line', (tester) async {
      final source = await enableWith(tester, ['fav1', 'fav2']);

      source.taskStatusUpdate(
        TaskStatusUpdate(taskFor('fav1'), TaskStatus.failed),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 failed'), findsOneWidget);
    });

    testWidgets('an empty library shows no status section', (tester) async {
      await pumpPage(tester, downloader);

      expect(find.text('Sync status'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  testWidgets('a browser shows concise unsupported message and no controls', (
    tester,
  ) async {
    final browser = MockSongDownloader();
    when(() => browser.localSyncSupported).thenReturn(false);
    when(() => browser.syncQuality).thenReturn(SyncQuality.compressed);
    when(() => browser.downloadFavorites).thenReturn(false);
    when(() => browser.syncFolderDisplay).thenReturn('Default');
    when(() => browser.hasCustomSettings).thenReturn(false);
    when(
      () => browser.syncProgress(),
    ).thenAnswer((_) async => const SyncProgress());
    when(() => browser.linkedServerName()).thenAnswer((_) async => null);

    await pumpPage(tester, browser);

    expect(find.byType(SegmentedButton<SyncQuality>), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.byIcon(Icons.settings_backup_restore), findsNothing);
    expect(find.text('Sync status'), findsNothing);
    expect(
      find.text('Local sync is only available in the native app.'),
      findsOneWidget,
    );
  });

  group('sync folder and reset', () {
    late Directory temp;
    late String appDir;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('sync-folder-page');
      appDir = path.join(temp.path, 'app-support', 'downloaded_songs');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    SongDownloader makeFolderDownloader({
      SyncFolderSafClient? saf,
      Future<String?> Function({String? initialSafUri})? pickDirectory,
    }) => SongDownloader(
      db: database,
      auth: auth,
      subsonic: subsonic,
      subsonicRepo: subsonicRepo,
      keyValue: keyValue,
      favorites: MockFavoritesRepository(),
      defaultDir: () async => appDir,
      cancelGroup: () async {},
      syncPass: () {},
      saf: saf,
      pickDirectory: pickDirectory,
    );

    testWidgets(
        'shows read-only Default label and Choose button without text fields',
        (tester) async {
      final source = makeFolderDownloader();
      await source.resolveSyncFolder();
      await pumpPage(tester, source);

      expect(find.text('Sync folder'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
      expect(find.text('Choose'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('Apply'), findsNothing);
      expect(find.text('Use default location'), findsNothing);
      expect(
        find.textContaining('Changing this moves the songs'),
        findsNothing,
      );
    });

    testWidgets('tapping Choose opens picker, updates folder, and handles cancel',
        (tester) async {
      final picked = path.join(temp.path, 'music-sync');
      var pickCount = 0;
      String? nextPick = picked;
      final source = makeFolderDownloader(
        pickDirectory: ({initialSafUri}) async {
          pickCount++;
          return nextPick;
        },
      );
      await source.resolveSyncFolder();
      await pumpPage(tester, source);

      await tester.tap(find.text('Choose'));
      await tester.pumpAndSettle();

      expect(pickCount, 1);
      expect(source.syncFolder, picked);
      expect(find.text(picked), findsOneWidget);

      nextPick = null;
      await tester.tap(find.text('Choose'));
      await tester.pumpAndSettle();

      expect(pickCount, 2);
      expect(source.syncFolder, picked);
    });

    testWidgets('tapping Choose reports picker errors', (tester) async {
      final source = makeFolderDownloader(
        pickDirectory: ({initialSafUri}) async =>
            throw const AppException('Picker unavailable'),
      );
      await source.resolveSyncFolder();
      await pumpPage(tester, source);

      await tester.tap(find.text('Choose'));
      await tester.pumpAndSettle();

      expect(find.text('Picker unavailable'), findsOneWidget);
      expect(source.syncFolderIsDefault, isTrue);
    });

    testWidgets('Android uses Choose button with no text input and formats SAF path',
        (tester) async {
      const safUri =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic%2FCrossonic';
      final saf = FakeSyncFolderSafClient()..validTrees.add(safUri);
      final source = makeFolderDownloader(
        saf: saf,
        pickDirectory: ({initialSafUri}) async => safUri,
      );
      await source.resolveSyncFolder();

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await pumpPage(tester, source);

        expect(find.text('Choose'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);

        await tester.tap(find.text('Choose'));
        await tester.pumpAndSettle();

        expect(source.syncFolder, safUri);
        expect(find.text('Internal storage/Music/Crossonic'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets(
        'top-right reset icon is disabled at defaults and resets after Yes confirmation',
        (tester) async {
      final customFolder = path.join(temp.path, 'custom-music');
      final source = makeFolderDownloader(
        pickDirectory: ({initialSafUri}) async => customFolder,
      );
      await source.resolveSyncFolder();
      await pumpPage(tester, source);

      IconButton resetButton() => tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.settings_backup_restore),
      );

      expect(resetButton().onPressed, isNull);

      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Original'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose'));
      await tester.pumpAndSettle();

      expect(resetButton().onPressed, isNotNull);

      // Declining the dialog leaves settings customized
      await tester.tap(find.byIcon(Icons.settings_backup_restore));
      await tester.pumpAndSettle();
      expect(find.text('Reset to defaults?'), findsOneWidget);

      await tester.tap(find.text('No'));
      await tester.pumpAndSettle();

      expect(source.downloadFavorites, isTrue);
      expect(source.syncQuality, SyncQuality.best);
      expect(source.syncFolder, customFolder);

      // Confirming resets all 3 settings
      await tester.tap(find.byIcon(Icons.settings_backup_restore));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();

      expect(source.downloadFavorites, isFalse);
      expect(source.syncQuality, SyncQuality.compressed);
      expect(source.syncFolderIsDefault, isTrue);
      expect(source.syncFolder, appDir);
      expect(find.text('Default'), findsOneWidget);
      expect(resetButton().onPressed, isNull);
    });
  });
}
