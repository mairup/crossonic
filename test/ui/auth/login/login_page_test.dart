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
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock
    with ChangeNotifier
    implements AuthRepository {}

class MockStackRouter extends Mock implements StackRouter {}

class MockPageRouteData extends Mock implements RouteData {}

void main() {
  late MockAuthRepository auth;
  late MockStackRouter router;
  late MockPageRouteData currentRoute;

  setUp(() {
    auth = MockAuthRepository();
    router = MockStackRouter();
    currentRoute = MockPageRouteData();

    when(() => auth.serverUri).thenReturn(Uri.parse('https://two.example.com'));
    when(() => auth.serverFeatures).thenReturn(
      ValueNotifier(
        ServerFeatures(
          supportsPasswordAuth: true,
          supportsTokenAuth: true,
        ),
      ),
    );
    when(() => auth.isAuthenticated).thenReturn(false);
    when(() => auth.hasServer).thenReturn(true);
    when(() => auth.logout(any())).thenAnswer((_) async {});

    when(() => currentRoute.name).thenReturn(LoginRoute.name);
    when(() => router.current).thenReturn(currentRoute);
    when(() => router.replaceAll(any())).thenAnswer((_) async {});
  });

  Widget buildPage() => ChangeNotifierProvider<AuthRepository>.value(
    value: auth,
    child: StackRouterScope(
      controller: router,
      stateHash: 0,
      child: const MaterialApp(home: LoginPage()),
    ),
  );

  testWidgets('canceling Change server keeps the server intact', (
    tester,
  ) async {
    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Change server'));
    await tester.pumpAndSettle();

    expect(find.text('Remove server?'), findsOneWidget);
    await tester.tap(find.text('No'));
    await tester.pumpAndSettle();

    verifyNever(() => auth.logout(any()));
    verifyNever(() => router.replaceAll(any()));
  });

  testWidgets(
    'confirming Change server routes to MainRoute when another server stays signed in',
    (tester) async {
      when(() => auth.logout(false)).thenAnswer((_) async {
        when(() => auth.isAuthenticated).thenReturn(true);
        when(() => auth.hasServer).thenReturn(true);
      });

      await tester.pumpWidget(buildPage());
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Change server'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();

      verify(() => auth.logout(false)).called(1);
      final captured =
          verify(() => router.replaceAll(captureAny())).captured.single
              as List<PageRouteInfo>;
      expect(captured.map((r) => r.routeName), [MainRoute.name]);
    },
  );

  testWidgets(
    'confirming Change server routes to ConnectServerRoute when no servers remain',
    (tester) async {
      when(() => auth.logout(false)).thenAnswer((_) async {
        when(() => auth.isAuthenticated).thenReturn(false);
        when(() => auth.hasServer).thenReturn(false);
      });

      await tester.pumpWidget(buildPage());
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Change server'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();

      verify(() => auth.logout(false)).called(1);
      final captured =
          verify(() => router.replaceAll(captureAny())).captured.single
              as List<PageRouteInfo>;
      expect(captured.map((r) => r.routeName), [ConnectServerRoute.name]);
    },
  );
}
