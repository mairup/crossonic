/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/home/home_page.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock
    with ChangeNotifier
    implements AuthRepository {}

class MockHomeLayoutSettings extends Mock
    with ChangeNotifier
    implements HomeLayoutSettings {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockLocalLibrarySource extends Mock
    with ChangeNotifier
    implements LocalLibrarySource {}

class MockSongDownloader extends Mock implements SongDownloader {}

void main() {
  late MockAuthRepository auth;
  late MockHomeLayoutSettings settings;
  late MockSubsonicRepository subsonic;
  late MockServerSupport supports;
  late MockMusicFoldersRepository musicFolders;
  late MockLocalLibrarySource library;
  late MockSongDownloader downloader;
  late StreamController<void> musicFolderStream;
  late HomeViewModel vm;

  setUp(() {
    auth = MockAuthRepository();
    settings = MockHomeLayoutSettings();
    subsonic = MockSubsonicRepository();
    supports = MockServerSupport();
    musicFolders = MockMusicFoldersRepository();
    library = MockLocalLibrarySource();
    downloader = MockSongDownloader();
    musicFolderStream = StreamController<void>.broadcast();

    when(() => settings.selectedOptions).thenReturn(const []);
    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => musicFolders.debounced)
        .thenAnswer((_) => musicFolderStream.stream);
    when(() => library.folder).thenReturn(null);
    when(() => library.hasFolder).thenReturn(false);
    when(() => library.scanning).thenReturn(false);
    when(() => library.folderDisplay).thenReturn('Not set');
    when(() => library.pickFolder())
        .thenAnswer((_) async => const Result.ok(false));
    when(() => library.scan()).thenAnswer((_) async => const ScanReport());
    when(() => auth.activeServerId).thenReturn(AuthRepository.localServerId);
  });

  tearDown(() async {
    vm.dispose();
    await musicFolderStream.close();
  });

  Widget buildPage() {
    vm = HomeViewModel(
      settings: settings,
      subsonicRepository: subsonic,
      musicFolders: musicFolders,
      localLibrary: library,
      downloader: downloader,
      authRepository: auth,
    );
    return ChangeNotifierProvider<HomeViewModel>.value(
      value: vm,
      child: const MaterialApp(home: Scaffold(body: HomePage())),
    );
  }

  testWidgets('Local active with no folder shows setup prompt and opens picker', (
    tester,
  ) async {
    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    expect(find.text('Local Music'), findsOneWidget);
    expect(find.text('Choose folder'), findsOneWidget);

    await tester.tap(find.text('Choose folder'));
    await tester.pumpAndSettle();

    verify(() => library.pickFolder()).called(1);
  });

  testWidgets(
    'Local active with folder shows folder bar, rescan button, and progress bar while scanning',
    (tester) async {
      when(() => library.folder).thenReturn('/Music/Personal');
      when(() => library.hasFolder).thenReturn(true);
      when(() => library.folderDisplay).thenReturn('/Music/Personal');
      when(() => library.scanning).thenReturn(true);

      await tester.pumpWidget(buildPage());
      await tester.pump();
      await tester.pump();

      expect(find.text('/Music/Personal'), findsOneWidget);
      expect(find.byTooltip('Change folder'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      final rescan = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.refresh),
      );
      expect(rescan.onPressed, isNull);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('remote server active hides local folder bar and setup prompt', (
    tester,
  ) async {
    when(() => auth.activeServerId).thenReturn('srv1');

    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    expect(find.text('Local Music'), findsNothing);
    expect(find.byTooltip('Change folder'), findsNothing);
  });
}
