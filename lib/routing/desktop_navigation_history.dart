/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart'
    show RouteMatch, StackRouter, UrlState;
import 'package:flutter/foundation.dart';

/// Tracks back/forward navigation history for native desktop builds.
///
/// `auto_route`'s built-in native `NavigationHistory` only supports `back()`
/// and throws on `forward()`. This controller mirrors URL-state changes into a
/// cursor-indexed stack so mouse buttons, trackpad swipes, and keyboard
/// shortcuts can move both backward and forward cleanly.
class DesktopNavigationHistory extends ChangeNotifier {
  static const int _maxEntries = 50;

  final StackRouter? _router;
  final Future<void> Function(RouteMatch route)? _navigate;

  final List<_HistoryEntry> _entries = [];
  int _index = -1;
  bool _isNavigating = false;

  DesktopNavigationHistory({required StackRouter this._router})
    : _navigate = null {
    final router = _router;
    if (router != null) {
      router.navigationHistory.addListener(_onRouterHistoryChanged);
      recordUrlState(router.navigationHistory.urlState);
    }
  }

  /// Test-only constructor that drives history transitions without a live
  /// [StackRouter].
  @visibleForTesting
  DesktopNavigationHistory.forTesting({
    required Future<void> Function(RouteMatch route) this._navigate,
  }) : _router = null;

  bool get canGoBack => !_isNavigating && _index > 0;

  bool get canGoForward =>
      !_isNavigating && _index >= 0 && _index < _entries.length - 1;

  int get length => _entries.length;

  int get currentIndex => _index;

  String? get currentUrl =>
      (_index >= 0 && _index < _entries.length) ? _entries[_index].url : null;

  void _onRouterHistoryChanged() {
    final router = _router;
    if (router == null) return;
    recordUrlState(router.navigationHistory.urlState);
  }

  @visibleForTesting
  void recordUrlState(UrlState newState) {
    if (_isNavigating || !newState.hasSegments) return;
    if (currentUrl == newState.url) return;

    // When the user pops via an in-app back button, the router lands on the
    // previous history entry; step the cursor back instead of pushing a
    // duplicate so Forward can still return to the popped page.
    if (!newState.shouldReplace &&
        _index > 0 &&
        _entries[_index - 1].url == newState.url) {
      _index--;
      notifyListeners();
      return;
    }

    final route = UrlState.toHierarchy(newState.segments);
    final entry = _HistoryEntry(route: route, url: newState.url);

    if (_index >= 0 && _index < _entries.length - 1) {
      _entries.removeRange(_index + 1, _entries.length);
    }

    if (newState.shouldReplace && _entries.isNotEmpty) {
      _entries[_index] = entry;
    } else {
      _entries.add(entry);
      if (_entries.length > _maxEntries) {
        _entries.removeAt(0);
      }
      _index = _entries.length - 1;
    }
    notifyListeners();
  }

  Future<bool> back() async {
    if (!canGoBack) return false;
    return _goToIndex(_index - 1);
  }

  Future<bool> forward() async {
    if (!canGoForward) return false;
    return _goToIndex(_index + 1);
  }

  Future<bool> _goToIndex(int targetIndex) async {
    final previousIndex = _index;
    _isNavigating = true;
    _index = targetIndex;
    notifyListeners();
    try {
      final route = _entries[targetIndex].route;
      if (_navigate != null) {
        await _navigate(route);
      } else {
        await _router?.navigateAll([route]);
      }
      return true;
    } catch (_) {
      _index = previousIndex;
      return false;
    } finally {
      _isNavigating = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _router?.navigationHistory.removeListener(_onRouterHistoryChanged);
    super.dispose();
  }
}

class _HistoryEntry {
  final RouteMatch route;
  final String url;

  const _HistoryEntry({required this.route, required this.url});
}
