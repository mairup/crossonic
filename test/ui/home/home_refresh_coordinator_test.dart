/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/ui/home/home_refresh_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the sections leg reads only after the work legs settled', () async {
    final sections = Completer<int>();
    final local = Completer<ScanReport?>();
    final servers = Completer<int>();
    final retry = Completer<int>();
    final started = <String>[];

    final coordinator = HomeRefreshCoordinator(
      sections: () {
        started.add("sections");
        return sections.future;
      },
      local: () {
        started.add("local");
        return local.future;
      },
      servers: () {
        started.add("servers");
        return servers.future;
      },
      retry: () {
        started.add("retry");
        return retry.future;
      },
    );

    final future = coordinator.run();
    expect(
      started,
      ["local", "servers", "retry"],
      reason: "the work legs must start before the first one settles",
    );

    var done = false;
    unawaited(future.then((_) => done = true));

    local.complete(const ScanReport(indexed: 2));
    await Future<void>.delayed(Duration.zero);
    expect(
      started,
      ["local", "servers", "retry"],
      reason: "the sections must not read the library before the scan "
          "committed (BUG B lag-one-gesture)",
    );

    retry.complete(1);
    servers.complete(2);
    await Future<void>.delayed(Duration.zero);
    expect(
      started,
      ["local", "servers", "retry", "sections"],
      reason: "the sections leg runs once every work leg settled",
    );
    expect(done, isFalse, reason: "the gesture must wait for the sections");

    sections.complete(3);
    final report = await future;

    expect(done, isTrue);
    expect(report.sections, 3);
    expect(report.local?.indexed, 2);
    expect(report.servers, 2);
    expect(report.retried, 1);
    expect(coordinator.running, isFalse);
  });

  test('a pull while one runs joins it instead of running again', () async {
    var runs = 0;
    final gate = Completer<void>();
    final coordinator = HomeRefreshCoordinator(
      sections: () async {
        runs++;
        await gate.future;
        return 1;
      },
      local: () async => null,
      servers: () async => 0,
      retry: () async => 0,
    );

    final first = coordinator.run();
    final second = coordinator.run();

    expect(identical(first, second), isTrue);
    expect(coordinator.running, isTrue);

    gate.complete();
    final reports = await Future.wait([first, second]);

    expect(runs, 1, reason: "the second pull must not start another pass");
    expect(reports[0], same(reports[1]));
    expect(coordinator.running, isFalse);
  });

  test('a failing leg is reported empty and does not abort the others', () async {
    final coordinator = HomeRefreshCoordinator(
      sections: () async => throw Exception("server unreachable"),
      local: () async => const ScanReport(indexed: 4, removed: 1),
      servers: () async => 2,
      retry: () async => 2,
    );

    final report = await coordinator.run();

    expect(report.sections, 0);
    expect(report.local?.indexed, 4);
    expect(report.local?.removed, 1);
    expect(report.servers, 2);
    expect(report.retried, 2);
    expect(coordinator.running, isFalse);
  });

  test('a failing server rescan is reported as zero and does not abort the others', () async {
    final coordinator = HomeRefreshCoordinator(
      sections: () async => 1,
      local: () async => const ScanReport(indexed: 1),
      servers: () async => throw Exception("registry unavailable"),
      retry: () async => 0,
    );

    final report = await coordinator.run();

    expect(report.servers, 0);
    expect(report.sections, 1);
    expect(report.local?.indexed, 1);
    expect(report.retried, 0);
    expect(coordinator.running, isFalse);
  });

  test('the gesture after a settled one starts the legs again', () async {
    var runs = 0;
    final coordinator = HomeRefreshCoordinator(
      sections: () async {
        runs++;
        return 1;
      },
      local: () async => null,
      servers: () async => 0,
      retry: () async => 0,
    );

    await coordinator.run();
    await coordinator.run();

    expect(runs, 2);
  });
}
