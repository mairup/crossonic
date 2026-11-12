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
// web ships with flutter_web_plugins as a transitive dependency; the reader
// test drives the real window.location through it
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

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

  group('initialBrowserLocation', () {
    // the reader is not injectable: it reads the live window.location, so the
    // tests drive the real location and restore it afterwards
    test('the legacy hash fragment survives the raw read', () {
      // the path strategy strips the hash from the document base at install
      // time; Uri.base therefore has no fragment, and only the raw
      // window.location still carries the /#/release/<id> target. The reader
      // must hand that fragment to the deep-link builder's legacy branch.
      final original = web.window.location.href;
      addTearDown(() => web.window.history.replaceState(null, '', original));
      web.window.history.pushState(
        null,
        '',
        '/#/release/14tIFIJmng7WLPUILKM81k',
      );

      final location = initialBrowserLocation();

      expect(location, isNotNull);
      expect(location!.fragment, '/release/14tIFIJmng7WLPUILKM81k');
      // the deep-link builder resolves the fragment only when it is a path
      expect(location.fragment, startsWith('/'));
    });

    test('a fragment without a matching location reads the live address', () {
      final original = web.window.location.href;
      addTearDown(() => web.window.history.replaceState(null, '', original));

      // the reader returns the address the page is on, not a stripped base
      final location = initialBrowserLocation();

      expect(location, isNotNull);
      expect(location, Uri.parse(web.window.location.href));
    });
  });
}
