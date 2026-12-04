import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/web_config/web_server_config.dart';
import 'package:crossonic/ui/auth/connect_server/connect_server_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

void main() {
  setUpAll(() {
    registerFallbackValue(Uri());
  });

  late MockAuthRepository auth;

  setUp(() {
    auth = MockAuthRepository();
  });

  ConnectServerViewModel buildViewModel() =>
      ConnectServerViewModel(authRepository: auth);

  ConnectServerViewModel buildConfigured(WebServerConfig config) =>
      ConnectServerViewModel(authRepository: auth, webConfig: config);

  WebServerConfig predefined() => WebServerConfig(
    servers: [
      PredefinedServer(url: 'https://one.example.com', label: 'One'),
      PredefinedServer(
        url: 'https://two.example.com',
        label: 'Two',
        isDefault: true,
      ),
    ],
  );

  group('connect', () {
    test('completes successfully when the repository connects', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();

      await vm.connect.execute(Uri.parse('https://music.example.com'));

      expect(vm.connect.completed, isTrue);
      expect(vm.connect.error, isFalse);
      expect(vm.connect.running, isFalse);
    });

    test('surfaces the error when the repository fails to connect', () async {
      final failure = Exception('unreachable');
      when(() => auth.connect(any()))
          .thenAnswer((_) async => Result.error(failure));
      final vm = buildViewModel();

      await vm.connect.execute(Uri.parse('https://music.example.com'));

      expect(vm.connect.error, isTrue);
      expect(vm.connect.completed, isFalse);
      expect((vm.connect.result as Err).error, same(failure));
    });

    test('strips a trailing slash from the path before connecting', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();

      await vm.connect.execute(Uri.parse('https://music.example.com/sub/'));

      final captured =
          verify(() => auth.connect(captureAny())).captured.single as Uri;
      expect(captured.path, '/sub');
    });

    test('leaves a path without a trailing slash untouched', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();

      await vm.connect.execute(Uri.parse('https://music.example.com/sub'));

      final captured =
          verify(() => auth.connect(captureAny())).captured.single as Uri;
      expect(captured.path, '/sub');
    });

    test('strips the trailing slash from a root path', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();

      await vm.connect.execute(Uri.parse('https://music.example.com/'));

      final captured =
          verify(() => auth.connect(captureAny())).captured.single as Uri;
      expect(captured.path, isEmpty);
    });

    test(
      'preserves scheme, host and port while normalizing the path',
      () async {
        when(() => auth.connect(any()))
            .thenAnswer((_) async => const Result.ok(null));
        final vm = buildViewModel();

        await vm.connect.execute(
          Uri.parse('https://music.example.com:8080/sub/'),
        );

        final captured =
            verify(() => auth.connect(captureAny())).captured.single as Uri;
        expect(captured.scheme, 'https');
        expect(captured.host, 'music.example.com');
        expect(captured.port, 8080);
        expect(captured.path, '/sub');
      },
    );
  });

  group('with a web config', () {
    WebServerConfig twoServers() => WebServerConfig(
      servers: [
        PredefinedServer(url: 'https://one.example.com', label: 'One'),
        PredefinedServer(
          url: 'https://two.example.com',
          label: 'Two',
          isDefault: true,
        ),
      ],
    );

    test('useServerPicker is true', () {
      final vm = buildConfigured(twoServers());

      expect(vm.useServerPicker, isTrue);
      expect(vm.locked, isFalse);
      expect(vm.serverOptions.length, 2);
    });

    test('selectedServer preselects the default', () {
      final vm = buildConfigured(twoServers());

      expect(vm.selectedServer, Uri.parse('https://two.example.com'));
      expect(vm.serverUrl, 'https://two.example.com');
    });

    test('does not use the base-URL prefill', () {
      final vm = buildConfigured(twoServers());

      expect(vm.serverUrl, isNot(serverUrlFromBase(Uri.base)));
    });

    test('selectServer updates the selection', () {
      final vm = buildConfigured(twoServers());

      vm.selectServer(vm.serverOptions.first);

      expect(vm.selectedServer, Uri.parse('https://one.example.com'));
      expect(vm.serverUrl, 'https://one.example.com');
    });

    test('lock auto-connects the default server', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final config = WebServerConfig(
        servers: [
          PredefinedServer(url: 'https://one.example.com', label: 'One'),
          PredefinedServer(
            url: 'https://two.example.com',
            label: 'Two',
            isDefault: true,
          ),
        ],
        lock: true,
      );

      final vm = buildConfigured(config);
      expect(vm.locked, isTrue);
      // the execute is fired in the constructor; let its future settle
      await Future<void>.delayed(Duration.zero);

      final captured =
          verify(() => auth.connect(captureAny())).captured.single as Uri;
      expect(captured, Uri.parse('https://two.example.com'));
      expect(vm.connect.completed, isTrue);
    });

    test('with no config useServerPicker is false and connect works', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();

      expect(vm.useServerPicker, isFalse);
      expect(vm.locked, isFalse);
      expect(vm.serverOptions, isEmpty);

      await vm.connect.execute(Uri.parse('https://music.example.com'));
      expect(vm.connect.completed, isTrue);
    });
  });

  group('custom server', () {
    test('setCustomServer switches to the free-text field and notifies', () {
      final vm = buildConfigured(predefined());
      var notified = false;
      vm.addListener(() => notified = true);

      vm.setCustomServer(true);

      expect(vm.customServer, isTrue);
      expect(notified, isTrue);
    });

    test('setCustomServer ignores a repeated value', () {
      final vm = buildConfigured(predefined());
      var notified = 0;
      vm.addListener(() => notified++);

      vm.setCustomServer(false);

      expect(vm.customServer, isFalse);
      expect(notified, 0);
    });

    test('setCustomServer is a no-op on a locked deployment', () {
      final config = WebServerConfig(
        servers: [
          PredefinedServer(url: 'https://one.example.com', label: 'One'),
        ],
        lock: true,
      );
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildConfigured(config);

      vm.setCustomServer(true);

      expect(vm.customServer, isFalse);
    });
  });

  group('connectFailed', () {
    test('stays false while connects succeed', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();

      await vm.connect.execute(Uri.parse('https://music.example.com'));

      expect(vm.connectFailed, isFalse);
    });

    test('is set by a failed connect and notified', () async {
      when(() => auth.connect(any()))
          .thenAnswer((_) async => Result.error(Exception('down')));
      final vm = buildViewModel();
      var notified = 0;
      vm.addListener(() => notified++);

      await vm.connect.execute(Uri.parse('https://music.example.com'));

      expect(vm.connectFailed, isTrue);
      expect(notified, greaterThan(0));
    });

    test('a retry clears the flag while it is in flight', () async {
      final retry = Completer<Result<void>>();
      var calls = 0;
      when(() => auth.connect(any())).thenAnswer((_) {
        calls++;
        if (calls == 1) {
          return Future.value(Result.error(Exception('down')));
        }
        return retry.future;
      });
      final vm = buildViewModel();
      await vm.connect.execute(Uri.parse('https://music.example.com'));
      expect(vm.connectFailed, isTrue);

      final second = vm.connect.execute(Uri.parse('https://music.example.com'));

      // the retry is running: the page no longer shows its Retry button
      expect(vm.connectFailed, isFalse);

      retry.complete(Result.error(Exception('still down')));
      await second;
      expect(vm.connectFailed, isTrue);
    });

    test('a successful retry leaves the flag cleared', () async {
      var calls = 0;
      when(() => auth.connect(any())).thenAnswer((_) async {
        calls++;
        return calls == 1
            ? Result.error(Exception('down'))
            : const Result.ok(null);
      });
      final vm = buildViewModel();
      await vm.connect.execute(Uri.parse('https://music.example.com'));
      expect(vm.connectFailed, isTrue);

      await vm.connect.execute(Uri.parse('https://music.example.com'));

      expect(vm.connectFailed, isFalse);
    });
  });

  group('serverUrlFromBase', () {
    test('keeps the origin of a root deployment', () {
      expect(
        serverUrlFromBase(Uri.parse('https://music.example.com/')),
        'https://music.example.com',
      );
    });

    test(
      'strips a share-link tail so a deep link does not fold into the URL',
      () {
        expect(
          serverUrlFromBase(Uri.parse('https://music.example.com/release/abc')),
          'https://music.example.com',
        );
        expect(
          serverUrlFromBase(
            Uri.parse('https://music.example.com/song/12%2F34'),
          ),
          'https://music.example.com',
        );
        expect(
          serverUrlFromBase(
            Uri.parse('https://music.example.com/playlist/create'),
          ),
          'https://music.example.com',
        );
      },
    );

    test('keeps a deployment prefix under a subpath', () {
      expect(
        serverUrlFromBase(Uri.parse('https://example.com/crossonic/')),
        'https://example.com/crossonic',
      );
      expect(
        serverUrlFromBase(
          Uri.parse('https://example.com/crossonic/release/abc'),
        ),
        'https://example.com/crossonic',
      );
    });

    test('keeps a path that is not a share-link tail', () {
      expect(
        serverUrlFromBase(Uri.parse('https://example.com/crossonic/settings')),
        'https://example.com/crossonic/settings',
      );
    });

    test('keeps a non-default port', () {
      expect(
        serverUrlFromBase(
          Uri.parse('https://example.com:8080/crossonic/release/abc'),
        ),
        'https://example.com:8080/crossonic',
      );
    });
  });
}
