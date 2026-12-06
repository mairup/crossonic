/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// The web login surface only exists on the browser platform: the VM build
// resolves web_login_form.dart to the noop implementation, so the real DOM
// form (mountDomLoginForm/unmountDomLoginForm) is invisible to `flutter test`
// and only runs under `flutter test --platform chrome test/web/`. These tests
// pin the real implementation against the live document, plus the two
// picker behaviours the web deployment depends on (the served-server
// dropdown and the locked single-server mode) on the same platform.

@TestOn('browser')
library;

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/web_config/web_server_config.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/auth/connect_server/connect_server_page.dart';
import 'package:crossonic/ui/auth/login/dom_login_form_host.dart';
import 'package:crossonic/ui/auth/login/dom_login_form_spec.dart';
import 'package:crossonic/ui/auth/login/web_login_form.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
// web ships as a transitive dependency of flutter_web_plugins; the tests need
// it to read the live document the way the implementation writes it
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockStackRouter extends Mock implements StackRouter {}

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

web.HTMLFormElement _mountedForm() =>
    web.document.querySelector('#crossonic-login-form')! as web.HTMLFormElement;

web.HTMLInputElement _input(String id) =>
    web.document.querySelector('#$id')! as web.HTMLInputElement;

/// The event type a form really fires on submit. It must be cancelable or
/// the implementation's preventDefault() is a no-op and the assertion on
/// defaultPrevented proves nothing.
web.Event _submitEvent() =>
    web.SubmitEvent('submit', web.SubmitEventInit(cancelable: true));

void main() {
  // the form and the bounds notifier are document-global state; every test
  // starts and ends from a clean document
  tearDown(() {
    unmountDomLoginForm();
    domLoginFormBounds.value = null;
  });

  group('mountDomLoginForm writes the real form', () {
    test('with the tokens password managers key on', () {
      final mounted = mountDomLoginForm(onSubmit: (_, __) {});
      expect(mounted, isTrue);

      final form = _mountedForm();
      expect(form.getAttribute('autocomplete'), 'on');
      expect(form.getAttribute('method'), 'post');
      expect(form.getAttribute('name'), 'crossonic-login');
      // the form must live in the document, not be detached
      expect(web.document.body?.contains(form), isTrue);

      final username = _input('crossonic-username');
      expect(username.type, 'text');
      expect(username.getAttribute('autocomplete'), 'username');
      expect(username.getAttribute('name'), 'username');
      expect(username.required, isTrue);

      final password = _input('crossonic-password');
      expect(password.type, 'password');
      expect(password.getAttribute('autocomplete'), 'current-password');
      expect(password.getAttribute('name'), 'password');
      expect(password.required, isTrue);

      // labels are wired to their inputs for click-to-focus
      expect(
        web.document
            .querySelector('label[for="crossonic-username"]')
            ?.textContent,
        'Username',
      );
      expect(
        web.document
            .querySelector('label[for="crossonic-password"]')
            ?.textContent,
        'Password',
      );

      final button = form.querySelector(
        'button[type="submit"]',
      ) as web.HTMLButtonElement?;
      expect(button?.textContent, 'Sign in');

      // the style block ships with the form so the inputs are visible
      final style = web.document.querySelector(
        '#crossonic-login-style',
      ) as web.HTMLStyleElement?;
      expect(style?.textContent, domLoginFormCss);
    });

    test('submit hands the typed credentials to the callback', () {
      final submitted = <List<String>>[];
      mountDomLoginForm(onSubmit: (u, p) => submitted.add([u, p]));

      _input('crossonic-username').value = 'alice';
      _input('crossonic-password').value = 's3cret';

      final event = _submitEvent();
      _mountedForm().dispatchEvent(event);

      // the page must not navigate away on submit
      expect(event.defaultPrevented, isTrue);
      expect(submitted, [
        ['alice', 's3cret'],
      ]);
    });

    test('submit with an empty field never fires the callback', () {
      var calls = 0;
      mountDomLoginForm(onSubmit: (_, __) => calls++);

      _input('crossonic-username').value = 'alice';
      _mountedForm().dispatchEvent(_submitEvent());
      expect(calls, 0);

      _input('crossonic-username').value = '';
      _input('crossonic-password').value = 's3cret';
      _mountedForm().dispatchEvent(_submitEvent());
      expect(calls, 0);
    });

    test('remounting replaces the form instead of stacking a second one', () {
      mountDomLoginForm(onSubmit: (_, __) {});
      mountDomLoginForm(onSubmit: (_, __) {});

      expect(
        web.document.querySelectorAll('#crossonic-login-form').length,
        1,
      );
      expect(
        web.document.querySelectorAll('#crossonic-login-style').length,
        1,
      );
    });

    test('unmount removes form and style and is safe when idle', () {
      mountDomLoginForm(onSubmit: (_, __) {});
      unmountDomLoginForm();

      expect(web.document.querySelector('#crossonic-login-form'), isNull);
      expect(web.document.querySelector('#crossonic-login-style'), isNull);

      // a second unmount (nothing mounted) must not throw
      unmountDomLoginForm();
    });

    test('bounds drive the visibility and position of the form', () {
      mountDomLoginForm(onSubmit: (_, __) {});
      final form = _mountedForm();

      // no bounds yet: hidden, so the form never flashes at 0,0
      expect(form.style.visibility, 'hidden');

      domLoginFormBounds.value = const DomLoginFormBounds(
        left: 10,
        top: 20,
        width: 430,
        height: 212,
      );
      expect(form.style.visibility, 'visible');
      expect(form.style.left, '10px');
      expect(form.style.top, '20px');
      expect(form.style.width, '430px');
      expect(form.style.maxHeight, '212px');

      // a collapsed box hides it again
      domLoginFormBounds.value = const DomLoginFormBounds(
        left: 0,
        top: 0,
        width: 0,
        height: 0,
      );
      expect(form.style.visibility, 'hidden');
    });
  });

  group('DomLoginFormHost on the browser platform', () {
    testWidgets('mounts the real DOM form while it is on screen', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: DomLoginFormHost(onSubmit: (_, __) {})),
      );
      await tester.pump();

      // the conditional export resolved to the web implementation: a real
      // form is in the document, not the VM noop
      expect(web.document.querySelector('#crossonic-login-form'), isNotNull);
      expect(
        _input('crossonic-username').getAttribute('autocomplete'),
        'username',
      );

      // and it reserves the layout space the form floats over
      final box = tester.widget<SizedBox>(
        find.descendant(
          of: find.byType(DomLoginFormHost),
          matching: find.byType(SizedBox),
        ),
      );
      expect(box.height, domLoginFormHeight);
    });
  });

  group('ConnectServerPage on the browser platform', () {
    late MockAuthRepository auth;
    late MockStackRouter router;

    setUpAll(() {
      registerFallbackValue(Uri());
      registerFallbackValue(<PageRouteInfo>[]);
      Provider.debugCheckInvalidValueType = null;
    });

    setUp(() {
      auth = MockAuthRepository();
      router = MockStackRouter();
      when(() => auth.connect(any()))
          .thenAnswer((_) async => const Result.ok(null));
      // connect completes and the page checks auth to pick the next route
      when(() => auth.isAuthenticated).thenReturn(false);
      when(() => router.replaceAll(any())).thenAnswer((_) async {});
    });

    Future<void> pump(
      WidgetTester tester, {
      required WebServerConfig config,
    }) async {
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

    testWidgets('the served config lists its servers in the dropdown', (
      tester,
    ) async {
      await pump(tester, config: _twoServers());

      final menu = find.byType(DropdownMenu<PredefinedServer>);
      expect(menu, findsOneWidget);
      expect(find.byType(FormBuilderTextField), findsNothing);

      final dropdown = tester.widget<DropdownMenu<PredefinedServer>>(menu);
      expect(dropdown.dropdownMenuEntries.map((entry) => entry.label), [
        'One',
        'Two',
      ]);
      // the entry marked default opens the picker
      expect(dropdown.initialSelection?.url, 'https://two.example.com');
      expect(find.text('Connect'), findsOneWidget);
    });

    testWidgets(
      'locked mode hides the picker and auto-connects the default server',
      (tester) async {
        await pump(tester, config: _twoServers(lock: true));

        expect(find.byType(DropdownMenu<PredefinedServer>), findsNothing);
        expect(find.byType(FormBuilderTextField), findsNothing);
        expect(find.text('Server'), findsOneWidget);
        expect(find.text('https://two.example.com'), findsOneWidget);

        // the locked deployment connects on its own, no tap needed
        final captured =
            verify(() => auth.connect(captureAny())).captured.single as Uri;
        expect(captured, Uri.parse('https://two.example.com'));
      },
    );
  });
}