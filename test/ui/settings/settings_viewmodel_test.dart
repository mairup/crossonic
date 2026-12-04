/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/ui/settings/settings_viewmodel.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockVersionRepository extends Mock implements VersionRepository {}

void main() {
  late MockAuthRepository auth;
  late MockVersionRepository version;

  setUp(() {
    auth = MockAuthRepository();
    version = MockVersionRepository();
    when(() => auth.addListener(any())).thenReturn(null);
    when(() => auth.removeListener(any())).thenReturn(null);
  });

  SettingsViewModel buildViewModel() => SettingsViewModel(
    authRepository: auth,
    versionRepository: version,
  );

  group('canLogout', () {
    test('is false without a registered server', () {
      when(() => auth.hasServer).thenReturn(false);
      when(() => auth.activeServerId).thenReturn(null);

      final vm = buildViewModel();

      expect(vm.canLogout, isFalse);
      vm.dispose();
    });

    test('is false while the local library is the active source', () {
      when(() => auth.hasServer).thenReturn(false);
      when(() => auth.activeServerId).thenReturn(AuthRepository.localServerId);

      final vm = buildViewModel();

      expect(vm.canLogout, isFalse);
      vm.dispose();
    });

    test('is true once a real server is active', () {
      when(() => auth.hasServer).thenReturn(true);
      when(() => auth.activeServerId).thenReturn('server-1');

      final vm = buildViewModel();

      expect(vm.canLogout, isTrue);
      vm.dispose();
    });
  });

  group('logout', () {
    test('marks logging out, notifies, and delegates to the repository',
        () async {
      when(() => auth.logout(any())).thenAnswer((_) async {});
      final vm = buildViewModel();
      expect(vm.loggingOut, isFalse);

      var notified = false;
      vm.addListener(() => notified = true);

      await vm.logout();

      expect(vm.loggingOut, isTrue);
      expect(notified, isTrue);
      verify(() => auth.logout(true)).called(1);
      vm.dispose();
    });

    test('a second call while one is in flight does not log out again',
        () async {
      final first = Completer<void>();
      when(() => auth.logout(any())).thenAnswer((_) => first.future);
      final vm = buildViewModel();

      final firstCall = vm.logout();
      await vm.logout();

      verify(() => auth.logout(true)).called(1);

      first.complete();
      await firstCall;
      vm.dispose();
    });

    test('a failing logout resets the flag, notifies and rethrows', () async {
      when(() => auth.logout(any())).thenThrow(Exception('offline'));
      final vm = buildViewModel();

      var notified = 0;
      vm.addListener(() => notified++);

      await expectLater(vm.logout(), throwsException);

      // once for the start, once for the reset
      expect(notified, 2);
      expect(vm.loggingOut, isFalse);
      vm.dispose();
    });
  });

  group('wiring', () {
    test('repository changes reach the viewmodel listeners', () {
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
      final added =
          verify(() => auth.addListener(captureAny())).captured.single;

      vm.dispose();

      final removed =
          verify(() => auth.removeListener(captureAny())).captured.single;
      // the same tear-off compares equal to the one registered above
      expect(removed, equals(added));
    });
  });
}
