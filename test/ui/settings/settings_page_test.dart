/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/settings/settings_page.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockVersionRepository extends Mock implements VersionRepository {}

class MockSongDownloader extends Mock implements SongDownloader {}

/// Hosts the page in a real AutoRouter scope and records the routes it pushes,
/// so a tap is observable without rendering the pushed pages.
class _RecordingRouter extends RootStackRouter {
  final pushes = <String>[];

  @override
  List<AutoRoute> get routes => [
    AutoRoute(path: '/settings', page: _SettingsPageRoute.page, initial: true),
  ];

  @override
  Future<T?> push<T extends Object?>(
    PageRouteInfo route, {
    OnNavigationFailure? onFailure,
  }) async {
    pushes.add(route.routeName);
    return null;
  }
}

class _SettingsPageRoute extends PageRouteInfo<void> {
  const _SettingsPageRoute({List<PageRouteInfo>? children})
    : super(_SettingsPageRoute.name, initialChildren: children);
  static const String name = 'SettingsPageRoute';
  static PageInfo page = PageInfo(name, builder: (data) => const SettingsPage());
}

/// The settings index page: where each tile sends the user, the entries that
/// are gone, and the conditional rows (local sync gate, logout availability).
void main() {
  setUpAll(() {
    registerFallbackValue(const ServersRoute());
    registerFallbackValue(const SyncRoute());
    // the repositories are mocked ChangeNotifiers handed through plain
    // providers; the mock is not driven as one, so skip the type check
    Provider.debugCheckInvalidValueType = null;
  });

  late MockAuthRepository auth;
  late MockVersionRepository version;
  late MockSongDownloader downloader;
  late _RecordingRouter router;

  setUp(() {
    auth = MockAuthRepository();
    version = MockVersionRepository();
    downloader = MockSongDownloader();
    when(() => auth.addListener(any())).thenReturn(null);
    when(() => auth.removeListener(any())).thenReturn(null);
    when(() => auth.logout(any())).thenAnswer((_) async {});
    when(() => auth.hasServer).thenReturn(false);
    when(() => auth.activeServerId).thenReturn(null);
    when(() => downloader.localSyncSupported).thenReturn(true);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    // the settings list builds its rows lazily; a short surface would leave
    // the logout row below the fold
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    router = _RecordingRouter();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthRepository>.value(value: auth),
          Provider<VersionRepository>.value(value: version),
          Provider<SongDownloader>.value(value: downloader),
        ],
        child: MaterialApp.router(routerConfig: router.config()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the Servers tile opens the server registry', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.text("Servers"));
    await tester.pumpAndSettle();

    expect(router.pushes, [ServersRoute.name]);
  });

  testWidgets('the Local Synchronization tile opens the sync page', (
    tester,
  ) async {
    await pumpPage(tester);

    await tester.tap(find.text("Local Synchronization"));
    await tester.pumpAndSettle();

    expect(router.pushes, [SyncRoute.name]);
  });

  testWidgets('a browser keeps no local synchronization entry', (tester) async {
    when(() => downloader.localSyncSupported).thenReturn(false);
    await pumpPage(tester);

    expect(find.text("Local Synchronization"), findsNothing);
    expect(find.text("Servers"), findsOneWidget);
  });

  testWidgets('the removed ListenBrainz entry is gone', (tester) async {
    await pumpPage(tester);

    expect(find.text("ListenBrainz"), findsNothing);
  });

  testWidgets('logout is hidden while the local library is the only source', (
    tester,
  ) async {
    when(() => auth.hasServer).thenReturn(false);
    when(() => auth.activeServerId).thenReturn(AuthRepository.localServerId);
    await pumpPage(tester);

    expect(find.text("Logout"), findsNothing);
  });

  testWidgets('a real server shows logout, and confirming signs out', (
    tester,
  ) async {
    when(() => auth.hasServer).thenReturn(true);
    when(() => auth.activeServerId).thenReturn('server-1');
    await pumpPage(tester);

    expect(find.text("Logout"), findsOneWidget);

    await tester.tap(find.text("Logout"));
    await tester.pumpAndSettle();
    expect(find.text("Logout?"), findsOneWidget);

    await tester.tap(find.text("Yes"));
    await tester.pumpAndSettle();

    verify(() => auth.logout(true)).called(1);
  });

  testWidgets('cancelling the logout dialog leaves the session alone', (
    tester,
  ) async {
    when(() => auth.hasServer).thenReturn(true);
    when(() => auth.activeServerId).thenReturn('server-1');
    await pumpPage(tester);

    await tester.tap(find.text("Logout"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("No"));
    await tester.pumpAndSettle();

    verifyNever(() => auth.logout(any()));
  });
}
