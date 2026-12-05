/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// Real-router coverage for the web picker-Connect dead end (BUG-1).
//
// connect_server_page_test.dart drives the page against a *mocked* router and
// only proves the page asks for LoginRoute; it cannot see a navigation the
// real AppRouter/swallowing. This file pumps the real AppRouter (the same one
// the app boots), cold-boots straight onto /auth/connect the way the web guard
// leaves the user, taps the predefined-server Connect button and asserts the
// app actually lands on Sign in.

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/data/repositories/web_config/web_server_config.dart';
import 'package:crossonic/routing/router.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

// BUG-1 repro: the real AuthRepository is a ChangeNotifier and the app hands
// it to the router as `reevaluateListenable` (main.dart). Every notifyListeners
// it fires re-runs the route guards. addServer notifies *before* connect
// returns (via _loadOpenSubsonicExtensions), so the mock must be a real
// ChangeNotifier that notifies mid-connect — a plain Mock never fires the
// guard re-evaluation and cannot see the navigation being reverted.
class MockAuthRepository extends Mock with ChangeNotifier
    implements AuthRepository {}

void main() {
  setUpAll(() {
    registerFallbackValue(Uri());
    // the harness provides a nullable WebServerConfig provider
    Provider.debugCheckInvalidValueType = null;
  });

  late MockAuthRepository auth;
  late AppRouter router;
  var hasServer = false;

  setUp(() {
    hasServer = false;
    auth = MockAuthRepository();
    when(() => auth.hasServer).thenAnswer((_) => hasServer);
    when(() => auth.isAuthenticated).thenReturn(false);
    when(() => auth.activeServerId).thenReturn(null);
    when(
      () => auth.serverUri,
    ).thenReturn(Uri.parse('https://music.example.com'));
    when(() => auth.serverFeatures).thenReturn(
      ValueNotifier(
        ServerFeatures(supportsPasswordAuth: true, supportsTokenAuth: true),
      ),
    );
    when(() => auth.connect(any())).thenAnswer((_) async {
      // the real addServer registers the server before it completes
      hasServer = true;
      // ...and notifies listeners *before* connect returns Ok (via
      // _loadOpenSubsonicExtensions -> notifyListeners). This is the exact
      // moment the app's guard re-evaluation fires while the connect command
      // is still in flight.
      auth.notifyListeners();
      return const Result.ok(null);
    });
    router = AppRouter(
      authRepository: auth,
      browserLocation: () => Uri.parse('http://localhost/auth/connect'),
    );
  });

  Future<void> pumpConnect(WidgetTester tester) async {
    // a desktop-sized viewport so the connect card lays out without overflow
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'),
          (call) async => call.method == 'check' ? ['wifi'] : null,
        );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<AuthRepository>.value(value: auth),
          Provider<WebServerConfig?>.value(
            value: WebServerConfig(
              servers: [
                PredefinedServer(
                  url: 'https://music.example.com',
                  label: 'Music',
                  isDefault: true,
                ),
              ],
            ),
          ),
        ],
        child: MaterialApp.router(
          // main.dart wires the AuthRepository as the router's
          // reevaluateListenable; without it the guard re-evaluation that
          // reverts the navigation never runs and the bug is invisible.
          routerConfig: router.config(
            reevaluateListenable: auth,
            deepLinkBuilder: router.deepLink,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('cold-booted picker Connect lands on Sign in', (tester) async {
    await pumpConnect(tester);

    // the predefined-server picker is up, with the default server selected
    expect(find.text('Connect Server'), findsOneWidget);
    expect(find.text('Music'), findsWidgets);
    expect(find.text('Connect'), findsOneWidget);

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    // the success transition actually navigates: Sign in, not the connect page
    expect(router.currentPath, '/auth/login');
    // "Sign in" is both the app bar title and the submit button
    expect(find.text('Sign in'), findsWidgets);
    expect(find.text('Connect Server'), findsNothing);
  });

  // BUG-1 regression: the auth repo's mid-connect notifyListeners() starts a
  // guard re-evaluation that captures the current stack ([ConnectServer]); the
  // connect command then completes and issues replaceAll([Login]). If the
  // re-evaluation resumes *after* the replaceAll it re-pushes the stale
  // ConnectServer match, stranding the user on "Connect Server" while the
  // address is already /auth/login (a manual reload lands on Sign in). This
  // forces that interleaving and asserts the app ends on Sign in.
  testWidgets('a mid-connect re-evaluation does not strand Connect Server', (
    tester,
  ) async {
    await pumpConnect(tester);
    expect(find.text('Connect Server'), findsOneWidget);

    // the server is now registered (as addServer does before it notifies)
    hasServer = true;
    // mid-connect auth notify -> guard re-evaluation captures [ConnectServer]
    auth.notifyListeners();
    // the connect command completes -> _onResult issues replaceAll([Login])
    // ignore: unused_result
    router.replaceAll([const LoginRoute()]);
    await tester.pumpAndSettle();

    // the user lands on Sign in, not stranded on the connect page
    expect(router.currentPath, '/auth/login');
    expect(router.current.name, LoginRoute.name);
    expect(find.text('Connect Server'), findsNothing);
  });
}