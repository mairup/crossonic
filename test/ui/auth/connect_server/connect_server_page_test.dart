/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/web_config/web_server_config.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/auth/connect_server/connect_server_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockStackRouter extends Mock implements StackRouter {}

class MockRouteMatch extends Mock implements RouteMatch {}

WebServerConfig _twoServers({bool lock = false}) => WebServerConfig(
  servers: [
    PredefinedServer(url: 'https://one.example.com', label: 'One'),
    PredefinedServer(
      url: 'https://two.example.com',
      label: 'Two',
      isDefault: true,
    ),
  ],
  lock: lock,
);

void main() {
  setUpAll(() {
    registerFallbackValue(Uri());
    registerFallbackValue(<PageRouteInfo>[]);
    Provider.debugCheckInvalidValueType = null;
  });

  late MockAuthRepository auth;
  late MockStackRouter router;

  setUp(() {
    auth = MockAuthRepository();
    router = MockStackRouter();
    when(() => auth.connect(any()))
        .thenAnswer((_) async => const Result.ok(null));
    // connect completes and the page checks auth to pick the next route
    when(() => auth.isAuthenticated).thenReturn(false);
    when(() => router.replaceAll(any())).thenAnswer((_) async {});
  });

  Future<void> pump(WidgetTester tester, {WebServerConfig? config}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<AuthRepository>.value(value: auth),
          Provider<WebServerConfig?>.value(value: config),
        ],
        child: MaterialApp(
          home: StackRouterScope(
            controller: router,
            stateHash: 0,
            child: const ConnectServerPage(),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'a config shows a dropdown of both servers, default preselected',
    (tester) async {
      await pump(tester, config: _twoServers());

      final menu = find.byType(DropdownMenu<PredefinedServer>);
      expect(menu, findsOneWidget);
      expect(find.byType(FormBuilderTextField), findsNothing);

      final dropdown = tester.widget<DropdownMenu<PredefinedServer>>(menu);
      expect(dropdown.dropdownMenuEntries.map((entry) => entry.label), [
        'One',
        'Two',
      ]);
      expect(dropdown.initialSelection?.url, 'https://two.example.com');

      // The default entry renders on the closed field.
      expect(find.text('Two'), findsWidgets);

      // Opening the menu renders both configured servers.
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('One'), findsWidgets);
      expect(find.text('Two'), findsWidgets);

      expect(find.text('Connect'), findsOneWidget);
    },
  );

  testWidgets('lock mode shows the URL text but no picker and no field', (
    tester,
  ) async {
    await pump(tester, config: _twoServers(lock: true));

    expect(find.byType(DropdownMenu<PredefinedServer>), findsNothing);
    expect(find.byType(FormBuilderTextField), findsNothing);
    expect(find.text('Server'), findsOneWidget);
    expect(find.text('https://two.example.com'), findsOneWidget);

    final captured =
        verify(() => auth.connect(captureAny())).captured.single as Uri;
    expect(captured, Uri.parse('https://two.example.com'));
  });

  testWidgets('lock mode with a completed connect routes onward', (
    tester,
  ) async {
    // a locked deployment auto-connects; once it finishes unauthenticated the
    // page sends the user to login rather than staying on the connect screen
    await pump(tester, config: _twoServers(lock: true));
    await tester.pumpAndSettle();

    verify(
      () => router.replaceAll(
        any(
          that: predicate<List<PageRouteInfo>>(
            (r) => r.any((p) => p.routeName == LoginRoute.name),
          ),
        ),
      ),
    ).called(1);
  });

  testWidgets('picker Connect advances an unauthenticated user to Sign in', (
    tester,
  ) async {
    // BUG-1 (web, P1): tapping Connect on the predefined-server picker
    // registered the server but never left the connect screen; only a manual
    // reload reached Sign in. The tap must run the same success transition
    // the custom-URL path and the locked auto-connect already perform.
    await pump(tester, config: _twoServers());

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    final captured =
        verify(() => auth.connect(captureAny())).captured.single as Uri;
    expect(captured, Uri.parse('https://two.example.com'));
    verify(
      () => router.replaceAll(
        any(
          that: predicate<List<PageRouteInfo>>(
            (r) => r.any((p) => p.routeName == LoginRoute.name),
          ),
        ),
      ),
    ).called(1);
  });

  testWidgets('no config keeps the free-text field', (tester) async {
    await pump(tester);

    expect(find.byType(FormBuilderTextField), findsOneWidget);
    expect(find.byType(DropdownMenu<PredefinedServer>), findsNothing);
    expect(find.text('Connect'), findsOneWidget);
  });

  testWidgets('"Choose predefined server" returns to the dropdown', (
    tester,
  ) async {
    await pump(
      tester,
      config: nativeServerConfig(['crossonic.example.com']),
    );

    await tester.tap(find.text('Use another server'));
    await tester.pumpAndSettle();
    expect(find.byType(FormBuilderTextField), findsOneWidget);

    await tester.tap(find.text('Choose predefined server'));
    await tester.pumpAndSettle();

    expect(find.byType(DropdownMenu<PredefinedServer>), findsOneWidget);
    expect(find.byType(FormBuilderTextField), findsNothing);
  });

  testWidgets('a failed locked connect shows Retry, and retrying goes on', (
    tester,
  ) async {
    var calls = 0;
    when(() => auth.connect(any())).thenAnswer((_) async {
      calls++;
      return calls == 1
          ? Result.error(Exception('down'))
          : const Result.ok(null);
    });

    await pump(tester, config: _twoServers(lock: true));
    await tester.pumpAndSettle();

    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    // the successful retry sends an unauthenticated user to login
    verify(
      () => router.replaceAll(
        any(
          that: predicate<List<PageRouteInfo>>(
            (r) => r.any((p) => p.routeName == LoginRoute.name),
          ),
        ),
      ),
    ).called(1);
    expect(find.text('Retry'), findsNothing);

    // let the failure's snackbar timer expire
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('an authenticated connect pops back to the caller', (
    tester,
  ) async {
    when(() => auth.isAuthenticated).thenReturn(true);
    when(() => router.canPop()).thenReturn(true);
    when(() => router.pop()).thenReturn(null);

    await pump(tester, config: _twoServers(lock: true));
    await tester.pumpAndSettle();

    verify(() => router.pop()).called(1);
    verifyNever(() => router.replaceAll(any()));
  });

  testWidgets(
    'an authenticated connect from the root replaces the stack with Main',
    (tester) async {
      when(() => auth.isAuthenticated).thenReturn(true);
      when(() => router.canPop()).thenReturn(false);

      await pump(tester, config: _twoServers(lock: true));
      await tester.pumpAndSettle();

      verify(
        () => router.replaceAll(
          any(
            that: predicate<List<PageRouteInfo>>(
              (r) => r.any((p) => p.routeName == MainRoute.name),
            ),
          ),
        ),
      ).called(1);
      verifyNever(() => router.pop());
    },
  );

  testWidgets('a native build lists its claimed hosts and a custom server', (
    tester,
  ) async {
    // what loadWebServerConfig hands the page off web: the build's own hosts
    final config = nativeServerConfig([
      'crossonic.example.com',
      'music.example.com',
    ]);
    await pump(tester, config: config);

    final menu = find.byType(DropdownMenu<PredefinedServer>);
    expect(menu, findsOneWidget);
    expect(find.byType(FormBuilderTextField), findsNothing);
    final dropdown = tester.widget<DropdownMenu<PredefinedServer>>(menu);
    expect(dropdown.dropdownMenuEntries.map((entry) => entry.label), [
      'crossonic.example.com',
      'music.example.com',
    ]);
    expect(
      dropdown.initialSelection?.url,
      'https://crossonic.example.com',
      reason: 'the primary host is preselected',
    );

    await tester.tap(find.text('Use another server'));
    await tester.pumpAndSettle();
    expect(find.byType(FormBuilderTextField), findsOneWidget);
    expect(find.text('Choose predefined server'), findsOneWidget);
  });
}
