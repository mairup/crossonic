/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/ui/settings/pages/servers_viewmodel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

ServerConfig server(String id, String host) =>
    ServerConfig(id: id, label: host, uri: Uri.parse("https://$host"));

/// The registry's native-only "Local library" entry (registry entry #1).
ServerConfig localServer() => ServerConfig(
  id: AuthRepository.localServerId,
  label: "Local library",
  uri: AuthRepository.localServerUri,
  isLocal: true,
);

/// The registry view the servers page reads. It keeps no copy of the registry
/// (the repository stays the owner), passes the page's actions through, and
/// follows the repository's notifications until it is disposed.
void main() {
  late MockAuthRepository auth;

  setUp(() {
    auth = MockAuthRepository();
    when(() => auth.addListener(any())).thenReturn(null);
    when(() => auth.removeListener(any())).thenReturn(null);
    when(() => auth.servers).thenReturn([server("A", "a.example.com")]);
    when(() => auth.activeServerId).thenReturn("A");
    when(() => auth.setActiveServer(any())).thenAnswer((_) async {});
    when(() => auth.removeServer(any())).thenAnswer((_) async {});
  });

  ServersViewModel buildViewModel() => ServersViewModel(authRepository: auth);

  test('servers is an unmodifiable view of the registry', () {
    final vm = buildViewModel();

    expect(vm.servers.map((s) => s.id), ["A"]);
    expect(
      () => vm.servers.add(server("B", "b.example.com")),
      throwsUnsupportedError,
    );
    vm.dispose();
  });

  test('web hides the local-library entry so it is not offered', () {
    when(() => auth.servers).thenReturn([
      localServer(),
      server("A", "a.example.com"),
    ]);
    final vm = ServersViewModel(authRepository: auth, isWeb: true);

    // The local library is native-only (SAF / dart:io folder index); on web it
    // must not appear in the list the page renders, so it cannot be selected
    // and strand the user on a sign-in page that can never authenticate.
    expect(vm.servers.map((s) => s.id), ["A"]);
    expect(vm.servers.where((s) => s.isLocal), isEmpty);
    vm.dispose();
  });

  test('native keeps the local-library entry', () {
    when(() => auth.servers).thenReturn([
      localServer(),
      server("A", "a.example.com"),
    ]);
    // isWeb defaults to kIsWeb, which is false under flutter_test (native path).
    final vm = ServersViewModel(authRepository: auth);

    expect(vm.servers.map((s) => s.id), [AuthRepository.localServerId, "A"]);
    vm.dispose();
  });

  test('activeServerId reads through to the repository', () {
    final vm = buildViewModel();
    expect(vm.activeServerId, "A");
    vm.dispose();
  });

  test('isAuthenticated delegates to the repository', () {
    when(() => auth.isServerAuthenticated("A")).thenReturn(true);
    final vm = buildViewModel();

    expect(vm.isAuthenticated("A"), isTrue);
    verify(() => auth.isServerAuthenticated("A")).called(1);
    vm.dispose();
  });

  test('setActive delegates to the repository', () async {
    final vm = buildViewModel();

    await vm.setActive("A");

    verify(() => auth.setActiveServer("A")).called(1);
    vm.dispose();
  });

  test('remove delegates to the repository', () async {
    final vm = buildViewModel();

    await vm.remove("A");

    verify(() => auth.removeServer("A")).called(1);
    vm.dispose();
  });

  test('repository notifications reach the view model listeners', () {
    final vm = buildViewModel();
    final listener =
        verify(() => auth.addListener(captureAny())).captured.single
            as void Function();
    var notified = false;
    vm.addListener(() => notified = true);

    listener();

    expect(notified, isTrue);
    vm.dispose();
  });

  test('dispose removes the listener it registered', () {
    final vm = buildViewModel();
    final added = verify(() => auth.addListener(captureAny())).captured.single;

    vm.dispose();

    final removed =
        verify(() => auth.removeListener(captureAny())).captured.single;
    expect(removed, equals(added));
  });
}
