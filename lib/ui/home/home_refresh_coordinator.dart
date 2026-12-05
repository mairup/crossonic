/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/logger/log.dart';

/// What one refresh gesture refreshed, for the page's log line and the tests:
/// the number of home sections whose reload was awaited, the local library
/// scan (null when no folder is configured), the number of registered servers
/// a rescan was started on, and the number of failed downloads whose cooldown
/// the gesture cleared.
typedef HomeRefreshReport = ({
  int sections,
  ScanReport? local,
  int retried,
  int servers,
});

/// Runs one refresh gesture over every source of the home page.
///
/// The work legs (local library scan, server rescans, download retry) run
/// concurrently with each other; the sections leg starts only once every
/// work leg has settled, because it reads the library the scans commit to —
/// run concurrently with them it would show the previous library and the new
/// content would appear one gesture late (BUG B, lag-one-gesture). A second
/// gesture while one is running joins it instead of starting the work twice,
/// and the future completes only when every leg has settled, so a refresh
/// indicator can stay up for exactly as long as the work takes. A leg that
/// fails is logged and reported as its empty value: one unreachable source
/// must not abort the others, and a reload that already ran is not undone by
/// the failure.
class HomeRefreshCoordinator {
  final Future<int> Function() _sections;
  final Future<ScanReport?> Function() _local;
  final Future<int> Function() _servers;
  final Future<int> Function() _retry;

  Future<HomeRefreshReport>? _running;

  HomeRefreshCoordinator({
    required Future<int> Function() sections,
    required Future<ScanReport?> Function() local,
    required this._servers,
    required Future<int> Function() retry,
  }) : _sections = sections,
       _local = local,
       _retry = retry;

  /// Whether a gesture is in flight.
  bool get running => _running != null;

  /// Refreshes every source, or joins the gesture already in flight.
  Future<HomeRefreshReport> run() {
    final running = _running;
    if (running != null) return running;
    // the wrapper clears the slot after the gesture settled; joiners get the
    // same future, so both pulls complete on the same result
    late final Future<HomeRefreshReport> future;
    future = _refresh().whenComplete(() {
      if (identical(_running, future)) _running = null;
    });
    _running = future;
    return future;
  }

  Future<HomeRefreshReport> _refresh() async {
    // the work legs commit to the library: the local scan writes its rows,
    // the server rescans start the server-side indexing, the retry fetches
    // pending downloads. They run concurrently with each other — all three
    // start below, in this order, before any awaits — and the sections leg
    // only starts once every one of them settled: it reads the library, so
    // starting it concurrently would read the pre-scan state and the new
    // content would appear one gesture late (BUG B, lag-one-gesture).
    final local = _guard("local library", _local, null);
    final servers = _guard("server rescans", _servers, 0);
    final retried = _guard("download retry", _retry, 0);
    final (scan, serversStarted, retriedCount) = await (
      local,
      servers,
      retried,
    ).wait;
    final sectionCount = await _guard("server home sections", _sections, 0);
    final localReport = scan == null
        ? "none"
        : "indexed=${scan.indexed} updated=${scan.updated} "
              "removed=${scan.removed}";
    Log.debug(
      "home refresh: sections=$sectionCount "
      "local=$localReport "
      "servers-rescanned=$serversStarted "
      "downloads-retried=$retriedCount",
    );
    return (
      sections: sectionCount,
      local: scan,
      retried: retriedCount,
      servers: serversStarted,
    );
  }

  Future<T> _guard<T>(String name, Future<T> Function() leg, T fallback) async {
    try {
      return await leg();
    } catch (e, st) {
      Log.debug("home refresh: $name failed", e: e, st: st);
      return fallback;
    }
  }
}
