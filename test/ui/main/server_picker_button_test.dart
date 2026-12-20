/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/main/server_picker_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockAuthRepository extends Mock
    with ChangeNotifier
    implements AuthRepository {}

class MockStackRouter extends Mock implements StackRouter {}

ServerConfig _localServer() => ServerConfig(
  id: AuthRepository.localServerId,
  label: 'Local',
  uri: AuthRepository.localServerUri,
  isLocal: true,
);

ServerConfig _remoteServer(String id, String host) => ServerConfig(
  id: id,
  label: host,
  uri: Uri.parse('https://$host'),
);

void main() {
  setUpAll(() {
    registerFallbackValue(const ConnectServerRoute());
  });

  late MockAuthRepository auth;
  late MockStackRouter router;

  setUp(() {
    auth = MockAuthRepository();
    router = MockStackRouter();
    when(() => router.stack).thenReturn(const []);
    when(() => router.push(any())).thenAnswer((_) async => null);
    when(() => auth.setActiveServer(any())).thenAnswer((_) async {});
  });

  Widget buildApp() => ChangeNotifierProvider<AuthRepository>.value(
    value: auth,
    child: StackRouterScope(
      controller: router,
      stateHash: 0,
      child: MaterialApp(
        home: Scaffold(appBar: AppBar(title: const ServerPickerButton())),
      ),
    ),
  );

  testWidgets('falls back to Home when no servers are registered', (
    tester,
  ) async {
    when(() => auth.servers).thenReturn(const []);
    when(() => auth.activeServerId).thenReturn(null);

    await tester.pumpWidget(buildApp());

    expect(find.text('Home'), findsOneWidget);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
  });

  testWidgets('switches between remote server and Local without pushing login', (
    tester,
  ) async {
    final remote = _remoteServer('srv1', 'music.example.com');
    final local = _localServer();
    when(() => auth.servers).thenReturn([local, remote]);
    when(() => auth.activeServerId).thenReturn('srv1');
    when(() => auth.isServerAuthenticated('srv1')).thenReturn(true);
    when(() => auth.isServerAuthenticated('local')).thenReturn(true);

    await tester.pumpWidget(buildApp());

    expect(find.text('music.example.com'), findsOneWidget);

    await tester.tap(find.text('music.example.com'));
    await tester.pumpAndSettle();

    expect(find.text('Local'), findsOneWidget);
    expect(find.text('Add server'), findsOneWidget);

    await tester.tap(find.text('Local'));
    await tester.pumpAndSettle();

    verify(() => auth.setActiveServer(AuthRepository.localServerId)).called(1);
    verifyNever(() => router.push(any()));
  });

  testWidgets('selecting an unauthenticated remote server pushes LoginRoute', (
    tester,
  ) async {
    final remote = _remoteServer('srv2', 'other.example.com');
    final local = _localServer();
    when(() => auth.servers).thenReturn([local, remote]);
    when(() => auth.activeServerId).thenReturn(AuthRepository.localServerId);
    when(() => auth.isServerAuthenticated('local')).thenReturn(true);
    when(() => auth.isServerAuthenticated('srv2')).thenReturn(false);

    await tester.pumpWidget(buildApp());

    await tester.tap(find.text('Local'));
    await tester.pumpAndSettle();
    expect(find.text('Not signed in'), findsOneWidget);

    await tester.tap(find.text('other.example.com'));
    await tester.pumpAndSettle();

    verify(() => auth.setActiveServer('srv2')).called(1);
    final pushed =
        verify(() => router.push(captureAny())).captured.single as PageRouteInfo;
    expect(pushed.routeName, LoginRoute.name);
  });

  testWidgets('Add server pushes ConnectServerRoute', (tester) async {
    final local = _localServer();
    when(() => auth.servers).thenReturn([local]);
    when(() => auth.activeServerId).thenReturn(AuthRepository.localServerId);
    when(() => auth.isServerAuthenticated('local')).thenReturn(true);

    await tester.pumpWidget(buildApp());

    await tester.tap(find.text('Local'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add server'));
    await tester.pumpAndSettle();

    final pushed =
        verify(() => router.push(captureAny())).captured.single as PageRouteInfo;
    expect(pushed.routeName, ConnectServerRoute.name);
  });
}
