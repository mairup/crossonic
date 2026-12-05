/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter/foundation.dart';

@immutable
class GlobalErrorEntry {
  final Object error;
  final StackTrace stackTrace;
  final DateTime time;

  const GlobalErrorEntry({
    required this.error,
    required this.stackTrace,
    required this.time,
  });

  String get text => "$error\n\n$stackTrace";
}

/// Collects the errors reported through `FlutterError.onError`,
/// `PlatformDispatcher.onError` and the root zone's error handler, so the
/// global error surface can show them (scrollable, selectable) in release
/// too. Everything recorded here is also written to the persisted log by
/// the handlers installed in `Log.init`.
class GlobalErrors extends ChangeNotifier {
  GlobalErrors();

  static final GlobalErrors instance = GlobalErrors();

  final List<GlobalErrorEntry> _entries = [];

  List<GlobalErrorEntry> get entries => List.unmodifiable(_entries);

  void record(Object error, StackTrace stackTrace) {
    _entries.add(
      GlobalErrorEntry(
        error: error,
        stackTrace: stackTrace,
        time: DateTime.now(),
      ),
    );
    notifyListeners();
  }

  @visibleForTesting
  void clearForTesting() {
    _entries.clear();
    notifyListeners();
  }
}