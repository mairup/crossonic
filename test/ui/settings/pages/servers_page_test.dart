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
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/settings/pages/servers_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

/// A router that hosts the page in a real AutoRouter scope and records the
/// route names pushed by it, so the tests can see where a tap sends the user
/// without rendering the pushed pages.
class _RecordingRouter extends RootStackRouter {
  final pushes = <String>[];

  @override
  List<AutoRoute> get routes => [
    AutoRoute(path: '/servers', page: _ServersPageRoute.page, initial: true),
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

class _ServersPageRoute extends PageRouteInfo<void> {
  const _ServersPageRoute({List<PageRouteInfo>? children})
    : super(_ServersPageRoute.name, initialChildren: children);
  static const String name = 'ServersPageRoute';
  static PageInfo page = PageInfo(name, builder: (data) => const ServersPage());
}

ServerConfig server(String id, String host) =>
    ServerConfig(id: id, label: host, uri: Uri.parse("https://$host"));

/// The acceptance surface: every registered server with its host and sign-in
/// state, the active marker, switching servers, removing a server, and adding
/// one through the existing connect flow.
void main() {
  late MockAuthRepository auth;
  late _RecordingRouter router;
  late ServerConfig a;
  late ServerConfig b;

  setUpAll(() {
    registerFallbackValue(const ConnectServerRoute());
    registerFallbackValue(const LoginRoute());
  });

  setUp(() {
    a = server("A", "music.example.com");
    b = server("B", "other.example.com");
    auth = MockAuthRepository();
    when(() => auth.serverFeatures).thenReturn(ValueNotifier(ServerFeatures()));
    when(() => auth.addListener(any())).thenReturn(null);
    when(() => auth.removeListener(any())).thenReturn(null);
    when(() => auth.setActiveServer(any())).thenAnswer((_) async {});
    when(() => auth.removeServer(any())).thenAnswer((_) async {});
  });

  void stubServers({
    required List<ServerConfig> servers,
    String? active,
    Set<String> authenticated = const {},
  }) {
    when(() => auth.servers).thenReturn(servers);
    when(() => auth.activeServerId).thenReturn(active);
    when(() => auth.isServerAuthenticated(any())).thenAnswer(
      (invocation) =>
          authenticated.contains(invocation.positionalArguments[0] as String),
    );
  }

  Future<void> pumpPage(WidgetTester tester) async {
    router = _RecordingRouter();
    await tester.pumpWidget(
      MultiProvider(
        providers: [ChangeNotifierProvider<AuthRepository>.value(value: auth)],
        child: MaterialApp.router(routerConfig: router.config()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders every server with its host and marks the active one', (
    tester,
  ) async {
    stubServers(servers: [a, b], active: "A", authenticated: {"A", "B"});

    await pumpPage(tester);

    expect(find.text("music.example.com"), findsWidgets);
    expect(find.text("other.example.com"), findsWidgets);
    expect(find.textContaining("Signed in"), findsNWidgets(2));

    final activeRow = tester.widget<ListTile>(
      find.ancestor(
        of: find.text("music.example.com"),
        matching: find.byType(ListTile),
      ),
    );
    expect((activeRow.leading as Icon).icon, Icons.check_circle);

    final inactiveRow = tester.widget<ListTile>(
      find.ancestor(
        of: find.text("other.example.com"),
        matching: find.byType(ListTile),
      ),
    );
    expect((inactiveRow.leading as Icon).icon, isNot(Icons.check_circle));
  });

  testWidgets('tapping server B calls setActiveServer("B")', (tester) async {
    stubServers(servers: [a, b], active: "A", authenticated: {"A", "B"});
    await pumpPage(tester);

    await tester.tap(find.text("other.example.com"));
    await tester.pumpAndSettle();

    verify(() => auth.setActiveServer("B")).called(1);
    expect(router.pushes, isEmpty);
  });

  testWidgets('confirming remove on server A calls removeServer("A")', (
    tester,
  ) async {
    stubServers(servers: [a, b], active: "A", authenticated: {"A", "B"});
    await pumpPage(tester);

    // every real server now has its own remove button, so target A's row
    final deleteA = find.descendant(
      of: find.ancestor(
        of: find.text("music.example.com"),
        matching: find.byType(ListTile),
      ),
      matching: find.byIcon(Icons.delete_outline),
    );
    await tester.tap(deleteA);
    await tester.pumpAndSettle();
    expect(find.text("Remove server?"), findsOneWidget);

    await tester.tap(find.text("Yes"));
    await tester.pumpAndSettle();

    verify(() => auth.removeServer("A")).called(1);
  });

  testWidgets('every real server offers a remove button', (tester) async {
    stubServers(servers: [a, b], active: "A", authenticated: {"A", "B"});
    await pumpPage(tester);

    // both real servers can be removed (only the last-server rule used to
    // hide the button on the first row)
    expect(find.byIcon(Icons.delete_outline), findsNWidgets(2));
  });

  testWidgets('Add server pushes the connect route', (tester) async {
    stubServers(servers: [a], active: "A", authenticated: {"A"});
    await pumpPage(tester);

    await tester.tap(find.text("Add server"));
    await tester.pumpAndSettle();

    expect(router.pushes, hasLength(1));
    expect(router.pushes.single, ConnectServerRoute.name);
  });

  testWidgets('selecting a server that is not signed in opens login', (
    tester,
  ) async {
    stubServers(servers: [a, b], active: "A", authenticated: {"A"});
    await pumpPage(tester);

    await tester.tap(find.text("other.example.com"));
    await tester.pumpAndSettle();

    verify(() => auth.setActiveServer("B")).called(1);
    expect(router.pushes, hasLength(1));
    expect(router.pushes.single, LoginRoute.name);
  });
}
