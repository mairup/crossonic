/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/routing/desktop_navigation_history.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

UrlState _urlState(String path, {bool shouldReplace = false}) {
  final match = RouteMatch(
    config: AutoRoute(
      page: PageInfo(path, builder: (_) => const SizedBox.shrink()),
      path: path,
    ),
    segments: [path],
    stringMatch: path,
    key: ValueKey(path),
  );
  return UrlState.fromSegments([match], shouldReplace: shouldReplace);
}

void main() {
  group('DesktopNavigationHistory', () {
    test('tracks entries and navigates back and forward', () async {
      final navigated = <String>[];
      final history = DesktopNavigationHistory.forTesting(
        navigate: (route) async => navigated.add(route.stringMatch),
      );
      addTearDown(history.dispose);

      history.recordUrlState(_urlState('/home'));
      history.recordUrlState(_urlState('/home/release/1'));
      history.recordUrlState(_urlState('/home/artist/2'));

      expect(history.length, 3);
      expect(history.currentUrl, '/home/artist/2');
      expect(history.canGoBack, isTrue);
      expect(history.canGoForward, isFalse);

      expect(await history.back(), isTrue);
      expect(history.currentUrl, '/home/release/1');
      expect(history.canGoBack, isTrue);
      expect(history.canGoForward, isTrue);
      expect(navigated, ['/home/release/1']);

      expect(await history.back(), isTrue);
      expect(history.currentUrl, '/home');
      expect(history.canGoBack, isFalse);
      expect(history.canGoForward, isTrue);
      expect(navigated, ['/home/release/1', '/home']);

      expect(await history.forward(), isTrue);
      expect(history.currentUrl, '/home/release/1');
      expect(history.canGoBack, isTrue);
      expect(history.canGoForward, isTrue);
      expect(navigated, ['/home/release/1', '/home', '/home/release/1']);

      expect(await history.forward(), isTrue);
      expect(history.currentUrl, '/home/artist/2');
      expect(history.canGoForward, isFalse);
    });

    test('truncates forward stack when navigating to a new route', () async {
      final history = DesktopNavigationHistory.forTesting(
        navigate: (_) async {},
      );
      addTearDown(history.dispose);

      history.recordUrlState(_urlState('/home'));
      history.recordUrlState(_urlState('/browse'));
      history.recordUrlState(_urlState('/playlists'));

      await history.back();
      expect(history.canGoForward, isTrue);

      history.recordUrlState(_urlState('/settings'));
      expect(history.length, 3);
      expect(history.currentUrl, '/settings');
      expect(history.canGoForward, isFalse);
      expect(history.canGoBack, isTrue);
    });

    test('steps cursor back on in-app pop so forward still works', () {
      final history = DesktopNavigationHistory.forTesting(
        navigate: (_) async {},
      );
      addTearDown(history.dispose);

      history.recordUrlState(_urlState('/home'));
      history.recordUrlState(_urlState('/home/release/42'));
      // Simulate pressing the AppBar back button, returning to /home.
      history.recordUrlState(_urlState('/home'));

      expect(history.length, 2);
      expect(history.currentIndex, 0);
      expect(history.currentUrl, '/home');
      expect(history.canGoBack, isFalse);
      expect(history.canGoForward, isTrue);
    });

    test('replaces current entry when shouldReplace is true', () {
      final history = DesktopNavigationHistory.forTesting(
        navigate: (_) async {},
      );
      addTearDown(history.dispose);

      history.recordUrlState(_urlState('/home'));
      history.recordUrlState(_urlState('/login', shouldReplace: true));

      expect(history.length, 1);
      expect(history.currentUrl, '/login');
      expect(history.canGoBack, isFalse);
    });

    test('ignores duplicate consecutive URLs and empty states', () {
      final history = DesktopNavigationHistory.forTesting(
        navigate: (_) async {},
      );
      addTearDown(history.dispose);

      history.recordUrlState(UrlState.fromSegments(const []));
      expect(history.length, 0);

      history.recordUrlState(_urlState('/home'));
      history.recordUrlState(_urlState('/home'));
      expect(history.length, 1);
    });

    test('restores index when navigation fails', () async {
      final history = DesktopNavigationHistory.forTesting(
        navigate: (_) async => throw StateError('boom'),
      );
      addTearDown(history.dispose);

      history.recordUrlState(_urlState('/home'));
      history.recordUrlState(_urlState('/browse'));

      expect(await history.back(), isFalse);
      expect(history.currentUrl, '/browse');
      expect(history.canGoBack, isTrue);
    });
  });
}
