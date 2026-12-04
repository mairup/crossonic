/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/models/server_features.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/auth/login/login_page.dart';
import 'package:crossonic/ui/auth/login/login_viewmodel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

/// A real router hosting the login page, with [replaceAll] recorded so the
/// "change server" action is observable without rendering the pushed page.
class _RecordingRouter extends RootStackRouter {
  final replaced = <List<PageRouteInfo>>[];

  @override
  List<AutoRoute> get routes => [
    AutoRoute(path: '/login', page: _LoginPageRoute.page, initial: true),
  ];

  @override
  Future<void> replaceAll(
    List<PageRouteInfo> routes, {
    OnNavigationFailure? onFailure,
    bool updateExistingRoutes = true,
  }) async {
    replaced.add(routes);
  }
}

class _LoginPageRoute extends PageRouteInfo<void> {
  const _LoginPageRoute({List<PageRouteInfo>? children})
    : super(_LoginPageRoute.name, initialChildren: children);
  static const String name = 'LoginPageRoute';
  static PageInfo page = PageInfo(name, builder: (data) => const LoginPage());
}

ServerFeatures bothMethods() => ServerFeatures(
  supportsPasswordAuth: true,
  apiKeyAuthentication: const {1},
);

void main() {
  setUpAll(() {
    registerFallbackValue(const <PageRouteInfo>[]);
    // the auth repository is a mocked ChangeNotifier handed through a plain
    // provider; the mock is not driven as one, so skip the type check
    Provider.debugCheckInvalidValueType = null;
  });

  late MockAuthRepository auth;
  late _RecordingRouter router;

  setUp(() {
    auth = MockAuthRepository();
    router = _RecordingRouter();
    when(() => auth.serverFeatures)
        .thenReturn(ValueNotifier(ServerFeatures(supportsPasswordAuth: true)));
    when(() => auth.serverUri).thenReturn(Uri.parse('https://music.example.com'));
    when(() => auth.logout(any())).thenAnswer((_) async {});
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [Provider<AuthRepository>.value(value: auth)],
        child: MaterialApp.router(routerConfig: router.config()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a username/password server shows the Flutter form fields', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.byKey(const ValueKey("username")), findsOneWidget);
    expect(find.byKey(const ValueKey("password")), findsOneWidget);
    expect(find.byKey(const ValueKey("apiKey")), findsNothing);
    // only one supported method, so there is no method dropdown
    expect(find.text("Auth method"), findsNothing);
    expect(find.text("https://music.example.com"), findsNothing);
    expect(find.text("music.example.com"), findsOneWidget);
  });

  testWidgets('switching the auth method swaps the field set', (tester) async {
    when(() => auth.serverFeatures).thenReturn(ValueNotifier(bothMethods()));
    await pumpPage(tester);

    expect(find.text("Auth method"), findsOneWidget);
    expect(find.byKey(const ValueKey("username")), findsOneWidget);

    // the closed field renders the selected item too, so open the dropdown
    // through its widget and pick from the menu it appends
    await tester.tap(find.byType(DropdownButtonFormField<AuthType>));
    await tester.pumpAndSettle();
    await tester.tap(find.text("API Key").last);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey("apiKey")), findsOneWidget);
    expect(find.byKey(const ValueKey("username")), findsNothing);
    expect(find.byKey(const ValueKey("password")), findsNothing);

    // and back to username/password
    await tester.tap(find.byType(DropdownButtonFormField<AuthType>));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Username/Password").last);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey("username")), findsOneWidget);
    expect(find.byKey(const ValueKey("apiKey")), findsNothing);
  });

  testWidgets(
    'change server drops the session URI and replaces the route with the '
    'connect flow',
    (tester) async {
      await pumpPage(tester);

      await tester.tap(find.byTooltip("Change server"));
      await tester.pumpAndSettle();

      verify(() => auth.logout(false)).called(1);
      expect(router.replaced, hasLength(1));
      expect(router.replaced.single.single, isA<ConnectServerRoute>());
    },
  );

  testWidgets('disposing the page tears down the view model cleanly', (
    tester,
  ) async {
    await pumpPage(tester);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
