/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/auth/login/dom_login_form_spec.dart';
import 'package:crossonic/ui/auth/login/login_viewmodel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('domLoginFormSpec', () {
    test('form is first and is autofill friendly', () {
      final spec = domLoginFormSpec();
      final form = spec.first;
      expect(form.tag, 'form');
      expect(form.attributes['id'], domFormId);
      expect(form.attributes['name'], 'crossonic-login');
      expect(form.attributes['autocomplete'], 'on');
      expect(form.attributes['method'], 'post');
    });

    test('username input targets password managers', () {
      final spec = domLoginFormSpec();
      final input = spec.singleWhere(
        (element) => element.attributes['id'] == 'crossonic-username',
      );
      expect(input.tag, 'input');
      expect(input.attributes['type'], 'text');
      expect(input.attributes['name'], 'username');
      expect(input.attributes['autocomplete'], 'username');
    });

    test('password input targets password managers', () {
      final spec = domLoginFormSpec();
      final input = spec.singleWhere(
        (element) => element.attributes['id'] == 'crossonic-password',
      );
      expect(input.tag, 'input');
      expect(input.attributes['type'], 'password');
      expect(input.attributes['name'], 'password');
      expect(input.attributes['autocomplete'], 'current-password');
    });

    test('submit button is present', () {
      final spec = domLoginFormSpec();
      final button = spec.singleWhere((element) => element.tag == 'button');
      expect(button.attributes['type'], 'submit');
      expect(button.text, 'Sign in');
    });

    test('labels are bound to the input ids', () {
      final spec = domLoginFormSpec();
      final usernameLabel = spec.singleWhere(
        (element) => element.tag == 'label' && element.text == 'Username',
      );
      final passwordLabel = spec.singleWhere(
        (element) => element.tag == 'label' && element.text == 'Password',
      );
      expect(usernameLabel.attributes['for'], 'crossonic-username');
      expect(passwordLabel.attributes['for'], 'crossonic-password');
    });

    test('contains no API-key field', () {
      final spec = domLoginFormSpec();
      final apiKeyElements = spec.where((element) {
        final name = element.attributes['name']?.toLowerCase() ?? '';
        final id = element.attributes['id']?.toLowerCase() ?? '';
        return name.contains('api') || id.contains('api');
      });
      expect(apiKeyElements, isEmpty);
    });
  });

  group('domLoginFormCss', () {
    test('styles the fixed dark form', () {
      expect(domLoginFormCss, contains('#crossonic-login-form'));
      expect(domLoginFormCss, contains('position: fixed'));
      expect(domLoginFormCss, contains('z-index: 1000'));
      expect(domLoginFormCss, contains('color-scheme: dark'));
    });
  });

  group('shouldUseDomLoginForm', () {
    test('true only on web with username/password auth', () {
      expect(
        shouldUseDomLoginForm(isWeb: true, authType: AuthType.usernamePassword),
        isTrue,
      );
    });

    test('false on web with API-key auth', () {
      expect(
        shouldUseDomLoginForm(isWeb: true, authType: AuthType.apiKey),
        isFalse,
      );
    });

    test('false off web for any auth type', () {
      for (final authType in AuthType.values) {
        expect(
          shouldUseDomLoginForm(isWeb: false, authType: authType),
          isFalse,
        );
      }
    });
  });
}
