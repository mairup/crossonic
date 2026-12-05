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
}