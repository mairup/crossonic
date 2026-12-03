/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:js_interop';

import 'package:flutter/foundation.dart';
// web ships as a transitive dependency of flutter_web_plugins; the login form
// needs real elements in the document so browser password managers find them
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

import 'package:crossonic/ui/auth/login/dom_login_form_spec.dart';

VoidCallback? _boundsListener;

void _applyBounds(web.HTMLElement form, DomLoginFormBounds? bounds) {
  if (bounds == null || bounds.width <= 0 || bounds.height <= 0) {
    form.style.visibility = 'hidden';
    return;
  }
  form.style
    ..visibility = 'visible'
    ..left = '${bounds.left}px'
    ..top = '${bounds.top}px'
    ..width = '${bounds.width}px'
    ..maxHeight = '${bounds.height}px'
    ..transform = 'none';
}

/// Builds the real HTML login form in the document and wires its submit event
/// to [onSubmit], so browser password managers can see and fill the inputs.
///
/// Any previous form is removed first, so there is never more than one form
/// and one style block in the document. Returns true once the form is mounted.
bool mountDomLoginForm({
  required void Function(String username, String password) onSubmit,
}) {
  unmountDomLoginForm();

  final style = web.document.createElement('style') as web.HTMLStyleElement
    ..id = 'crossonic-login-style'
    ..textContent = domLoginFormCss;
  web.document.head?.append(style);

  web.HTMLElement? form;
  for (final spec in domLoginFormSpec()) {
    final element = web.document.createElement(spec.tag) as web.HTMLElement;
    for (final entry in spec.attributes.entries) {
      element.setAttribute(entry.key, entry.value);
    }
    if (spec.text != null) {
      element.textContent = spec.text;
    }
    if (form == null) {
      form = element;
    } else {
      form.append(element);
    }
  }

  final loginForm = form;
  if (loginForm == null) return false;
  _applyBounds(loginForm, domLoginFormBounds.value);
  _boundsListener = () => _applyBounds(loginForm, domLoginFormBounds.value);
  domLoginFormBounds.addListener(_boundsListener!);
  web.document.body?.append(loginForm);

  loginForm.addEventListener(
    'submit',
    ((web.Event event) {
      event.preventDefault();
      final usernameInput = loginForm.querySelector(
        '#crossonic-username',
      ) as web.HTMLInputElement?;
      final passwordInput = loginForm.querySelector(
        '#crossonic-password',
      ) as web.HTMLInputElement?;
      final username = usernameInput?.value ?? '';
      final password = passwordInput?.value ?? '';
      if (username.isNotEmpty && password.isNotEmpty) {
        onSubmit(username, password);
      }
    }).toJS,
  );

  (loginForm.querySelector('#crossonic-username') as web.HTMLInputElement?)
      ?.focus();
  return true;
}

/// Removes the form and its style block, if they are currently in the
/// document. Safe to call when nothing is mounted.
void unmountDomLoginForm() {
  if (_boundsListener != null) {
    domLoginFormBounds.removeListener(_boundsListener!);
    _boundsListener = null;
  }
  web.document.querySelector('#crossonic-login-form')?.remove();
  web.document.querySelector('#crossonic-login-style')?.remove();
}
