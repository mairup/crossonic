/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/auth/login/login_viewmodel.dart';

class DomElementSpec {
  final String tag;
  final Map<String, String> attributes;
  final String? text;

  const DomElementSpec({
    required this.tag,
    this.attributes = const {},
    this.text,
  });
}

const String domFormId = 'crossonic-login-form';

List<DomElementSpec> domLoginFormSpec() {
  return const [
    DomElementSpec(
      tag: 'form',
      attributes: {
        'id': domFormId,
        'name': 'crossonic-login',
        'autocomplete': 'on',
        'method': 'post',
      },
    ),
    DomElementSpec(
      tag: 'label',
      attributes: {'for': 'crossonic-username'},
      text: 'Username',
    ),
    DomElementSpec(
      tag: 'input',
      attributes: {
        'id': 'crossonic-username',
        'name': 'username',
        'type': 'text',
        'autocomplete': 'username',
        'autocapitalize': 'off',
        'spellcheck': 'false',
        'inputmode': 'text',
        'placeholder': 'Username',
        'required': '',
      },
    ),
    DomElementSpec(
      tag: 'label',
      attributes: {'for': 'crossonic-password'},
      text: 'Password',
    ),
    DomElementSpec(
      tag: 'input',
      attributes: {
        'id': 'crossonic-password',
        'name': 'password',
        'type': 'password',
        'autocomplete': 'current-password',
        'placeholder': 'Password',
        'required': '',
      },
    ),
    DomElementSpec(
      tag: 'button',
      attributes: {'type': 'submit'},
      text: 'Sign in',
    ),
  ];
}

const String domLoginFormCss = '''
#crossonic-login-form {
  position: fixed;
  left: 50%;
  top: 50%;
  transform: translate(-50%, -50%);
  width: 430px;
  max-width: calc(100vw - 32px);
  padding: 32px 48px;
  box-sizing: border-box;
  background: #1e1e1e;
  border-radius: 15px;
  color-scheme: dark;
  color: #e0e0e0;
  font-family: system-ui;
  z-index: 1000;
}
#crossonic-login-form label {
  display: block;
  margin: 8px 0 4px;
  font-size: 14px;
}
#crossonic-login-form input {
  width: 100%;
  padding: 10px 12px;
  border: 1px solid #444;
  border-radius: 4px;
  background: #262626;
  color: #e0e0e0;
  font-size: 14px;
  box-sizing: border-box;
}
#crossonic-login-form button {
  margin-top: 16px;
  width: 100%;
  padding: 10px;
  background: #2563eb;
  color: white;
  border: none;
  border-radius: 4px;
  font-size: 14px;
  cursor: pointer;
}
''';

bool shouldUseDomLoginForm({required bool isWeb, required AuthType authType}) {
  return isWeb && authType == AuthType.usernamePassword;
}
