/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/config/boot_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group("BootReport.run", () {
    test("a successful stage is recorded ok with its duration", () async {
      final boot = BootReport();

      final result = await boot.run("settings", () async => 42);

      expect(result, 42);
      final stage = boot.stages.single;
      expect(stage.name, "settings");
      expect(stage.status, BootStageStatus.ok);
      expect(stage.duration, isNotNull);
      expect(boot.problems, isEmpty);
    });

    test("a throwing stage is recorded failed, named, and swallowed", () async {
      final boot = BootReport();

      // the beta+46 killer: StateError: No element from a stale pointer
      final result = await boot.run(
        "queue",
        () async => throw StateError("No element"),
      );

      expect(result, isNull);
      final stage = boot.stages.single;
      expect(stage.name, "queue");
      expect(stage.status, BootStageStatus.failed);
      expect(stage.error, isStateError);
      expect(stage.error.toString(), contains("No element"));
      // the report names the stage and carries the exception text
      expect(boot.problems.single.name, "queue");
      expect(boot.describe(), contains("queue"));
      expect(boot.describe(), contains("No element"));
      expect(boot.hasFatalError, isFalse);
    });

    test("a hanging stage times out and startup continues without it", () async {
      final boot = BootReport();

      // a stage that never completes on its own; the short timeout fires
      // in real time and startup continues without it
      final never = Completer<int>();
      final result = boot.run(
        "auth",
        () => never.future,
        timeout: const Duration(milliseconds: 50),
      );

      expect(await result, isNull);
      final stage = boot.stages.single;
      expect(stage.status, BootStageStatus.timedOut);
      expect(boot.problems.single.name, "auth");
      expect(boot.describe(), contains("TIMED OUT"));
    });

    test("problems exclude running and ok stages", () async {
      final boot = BootReport();

      final never = Completer<void>();
      final okFuture = boot.run("favorites", () async {});
      final hangFuture = boot.run(
        "downloader",
        () => never.future,
        timeout: const Duration(milliseconds: 50),
      );
      await okFuture;
      await hangFuture;

      expect(boot.stages, hasLength(2));
      expect(boot.problems, hasLength(1));
      expect(boot.problems.single.name, "downloader");
    });

    test("markFirstFrameBuilt is idempotent and observable", () async {
      final boot = BootReport();
      expect(boot.firstFrameBuilt, isFalse);

      boot.markFirstFrameBuilt();
      boot.markFirstFrameBuilt();

      expect(boot.firstFrameBuilt, isTrue);
    });

    test("a fatal error is recorded and shown by describe", () async {
      final boot = BootReport();

      boot.setFatalError(StateError("wiring failed"), StackTrace.current);

      expect(boot.hasFatalError, isTrue);
      expect(boot.fatalError, isStateError);
      expect(boot.describe(), contains("wiring failed"));
    });
  });

  group("BootReport late completion", () {
    // The +53 phone report: 'downloader init' timed out behind a slow
    // migration and stayed off for the whole session even though the
    // operation was still running. A timed-out stage now keeps a
    // background watch: its settled result folds back into the record.
    test("a timed-out stage that completes later is folded back into the report", () async {
      final boot = BootReport();
      final gate = Completer<int>();
      final result = boot.run(
        "downloader init",
        () => gate.future,
        timeout: const Duration(milliseconds: 50),
      );

      expect(await result, isNull);
      expect(boot.stages.single.status, BootStageStatus.timedOut);
      expect(boot.problems.single.name, "downloader init");

      // the operation keeps running in the background; when it lands,
      // the record folds back to ok and the stage leaves problems
      gate.complete(7);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final stage = boot.stages.single;
      expect(stage.status, BootStageStatus.ok);
      expect(stage.completedLate, isTrue);
      expect(boot.problems, isEmpty);
      expect(boot.describe(), contains("completed after timeout"));
      expect(boot.describeOneLine(), contains("downloader init: ok"));
    });

    test("a timed-out stage that fails later is recorded failed with its error", () async {
      final boot = BootReport();
      final gate = Completer<int>();
      final result = boot.run(
        "favorites",
        () => gate.future,
        timeout: const Duration(milliseconds: 50),
      );

      expect(await result, isNull);

      gate.completeError(StateError("late failure"));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final stage = boot.stages.single;
      expect(stage.status, BootStageStatus.failed);
      expect(stage.completedLate, isTrue);
      expect(stage.error, isStateError);
      expect(boot.problems.single.name, "favorites");
      expect(boot.describe(), contains("FAILED (after timeout)"));
    });

    test("a late fold never touches a record that already settled", () async {
      final boot = BootReport();
      // two stages share a name: the first settles ok, the second times
      // out; the late fold must only touch the timed-out record
      await boot.run("sync", () async => 1);
      final gate = Completer<int>();
      final result = boot.run(
        "sync",
        () => gate.future,
        timeout: const Duration(milliseconds: 50),
      );
      expect(await result, isNull);

      gate.complete(2);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(boot.stages[0].status, BootStageStatus.ok);
      expect(boot.stages[0].completedLate, isFalse);
      expect(boot.stages[1].status, BootStageStatus.ok);
      expect(boot.stages[1].completedLate, isTrue);
      expect(boot.problems, isEmpty);
    });

    test("a stage that never settles stays timed out", () async {
      final boot = BootReport();
      final result = boot.run(
        "queue",
        () => Completer<int>().future,
        timeout: const Duration(milliseconds: 50),
      );

      expect(await result, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(boot.stages.single.status, BootStageStatus.timedOut);
      expect(boot.stages.single.completedLate, isFalse);
      expect(boot.problems.single.name, "queue");
    });
  });
}