/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

@TestOn('browser')
library;

import 'dart:ui_web' as ui_web;

import 'package:crossonic/utils/web_url_strategy_web.dart';
import 'package:flutter_test/flutter_test.dart';

/// A browser location with a root base href: the address-bar write is the
/// web entry point, and a wrong conditional-export selector compiles clean
/// on native while silently leaving hash routing, so the strategy is
/// exercised against the location interface it is built on.
class _FakeLocation implements ui_web.PlatformLocation {
  String pathname = '/';
  String search = '';
  String? hash = '';
  Object? state;

  @override
  String getBaseHref() => '/';

  @override
  void addPopStateListener(ui_web.EventListener fn) {}

  @override
  void removePopStateListener(ui_web.EventListener fn) {}

  @override
  void pushState(Object? state, String title, String url) {
    final location = Uri.parse(url);
    pathname = location.path;
    search = location.query.isEmpty ? '' : '?${location.query}';
    hash = location.fragment.isEmpty ? '' : '#${location.fragment}';
    this.state = state;
  }

  @override
  void replaceState(Object? state, String title, String url) {
    pushState(state, title, url);
  }

  @override
  void go(int count) {}
}

void main() {
  group('CanonicalPathUrlStrategy', () {
    test('the router path is written as the canonical URL', () {
      final location = _FakeLocation();
      final strategy = CanonicalPathUrlStrategy(location);
      expect(strategy.prepareExternalUrl('/home/release/x'), '/release/x');
      expect(strategy.prepareExternalUrl('/home'), '/');
      expect(strategy.prepareExternalUrl('/home/releases?mode=x'), '/releases');
    });

    test('a pushed state reads back as the canonical path', () {
      final location = _FakeLocation();
      final strategy = CanonicalPathUrlStrategy(location);
      strategy.pushState({}, '', '/home/release/y');
      expect(location.pathname, '/release/y');
      expect(strategy.getPath(), '/release/y');
      expect(
        strategy.prepareExternalUrl('/home/song/12%2F34'),
        '/song/12%2F34',
      );
    });
  });
}
