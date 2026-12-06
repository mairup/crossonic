/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/config/boot_report.dart';
import 'package:crossonic/config/bootstrapper.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log_repository.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

/// The boot contract: the first frame never waits for startup. A stage
/// that throws or hangs is named on the "Starting up" screen with its
/// exception text; a black screen with no text must be impossible.
void main() {
  setUp(() {
    BootReport.instance.resetForTesting();
  });

  String selectableText(WidgetTester tester) {
    final finder = find.byType(SelectableText);
    expect(finder, findsWidgets);
    return tester
        .widgetList<SelectableText>(finder)
        .map((w) => w.data ?? "")
        .join("\n");
  }

  testWidgets(
    "a failing startup stage is named on the startup screen and the app still renders",
    (tester) async {
      // holds the provider list so the report frame is observable before
      // the app swaps in
      final gate = Completer<void>();

      await tester.pumpWidget(
        Bootstrapper(
          methodChannelService: MethodChannelService(),
          logRepository: LogRepository(),
          providerFactory: ({
            required MethodChannelService methodChannelService,
            required LogRepository logRepository,
            BootReport? bootReport,
          }) async {
            // the queue stage throws (the stale-pointer killer): recorded,
            // swallowed, and named — startup continues
            await bootReport!.run(
              "queue",
              () async => throw StateError("No element"),
            );
            await gate.future;
            return const <SingleChildWidget>[];
          },
          appBuilder: (context, providers) => const Directionality(
          textDirection: TextDirection.ltr,
          child: Text("APP READY"),
        ),
        ),
      );

      // first frame: the startup screen, never a black one
      expect(find.textContaining("Starting up"), findsOneWidget);

      await tester.pump();
      // the failed stage is named with its exception text
      expect(find.textContaining("did not complete"), findsOneWidget);
      expect(selectableText(tester), contains("queue"));
      expect(selectableText(tester), contains("No element"));

      // the providers arrive: the app renders anyway
      gate.complete();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text("APP READY"), findsOneWidget);
    },
  );

  testWidgets(
    "a fatal wiring failure shows the error text instead of a black screen",
    (tester) async {
      await tester.pumpWidget(
        Bootstrapper(
          methodChannelService: MethodChannelService(),
          logRepository: LogRepository(),
          providerFactory: ({
            required MethodChannelService methodChannelService,
            required LogRepository logRepository,
            BootReport? bootReport,
          }) async {
            await bootReport!.run(
              "queue",
              () async => throw StateError("No element"),
            );
            throw StateError("wiring failed");
          },
        ),
      );

      await tester.pump();
      await tester.pump();

      expect(find.text("Crossonic could not start"), findsOneWidget);
      final text = selectableText(tester);
      expect(text, contains("wiring failed"));
      // the stage report rides along: the failing stage is named
      expect(text, contains("queue"));
      expect(text, contains("No element"));
    },
  );

  testWidgets("the app renders once the providers are ready", (tester) async {
    await tester.pumpWidget(
      Bootstrapper(
        methodChannelService: MethodChannelService(),
        logRepository: LogRepository(),
        providerFactory: ({
          required MethodChannelService methodChannelService,
          required LogRepository logRepository,
          BootReport? bootReport,
        }) async => const <SingleChildWidget>[],
        appBuilder: (context, providers) => const Directionality(
          textDirection: TextDirection.ltr,
          child: Text("APP READY"),
        ),
      ),
    );

    expect(find.text("Starting up…"), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text("APP READY"), findsOneWidget);
    expect(BootReport.instance.firstFrameBuilt, isTrue);
  });

  testWidgets("a hanging startup escalates to the stage report after 15 s", (
    tester,
  ) async {
    final completer = Completer<List<SingleChildWidget>>();

    await tester.pumpWidget(
      Bootstrapper(
        methodChannelService: MethodChannelService(),
        logRepository: LogRepository(),
        providerFactory: ({
          required MethodChannelService methodChannelService,
          required LogRepository logRepository,
          BootReport? bootReport,
        }) async {
          // the auth stage hangs; its own timeout (20 s) is longer than
          // the first-frame watchdog (15 s), so the watchdog fires first
          final providers = await bootReport!.run(
            "auth",
            () => completer.future,
            timeout: BootReport.authTimeout,
          );
          return providers ?? const <SingleChildWidget>[];
        },
        appBuilder: (context, providers) => const Directionality(
          textDirection: TextDirection.ltr,
          child: Text("APP READY"),
        ),
      ),
    );

    expect(find.text("Starting up…"), findsOneWidget);

    // past the first-frame watchdog: the report shows, naming the running
    // stage — the user sees text, not a black screen
    await tester.pump(
      BootReport.firstFrameTimeout + const Duration(seconds: 1),
    );
    expect(
      find.textContaining("taking longer than expected"),
      findsOneWidget,
    );
    expect(selectableText(tester), contains("auth"));
    expect(selectableText(tester), contains("running"));

    // the stage eventually completes: the timeout is cancelled and the
    // app renders — no pending timers left behind
    completer.complete(const <SingleChildWidget>[]);
    await tester.pump();
    await tester.pump();
    expect(find.text("APP READY"), findsOneWidget);
  });

  testWidgets(
    "the factory receives the bootstrapper's services and boot report",
    (tester) async {
      // Regression: the default wiring calls the real createProviders, which
      // takes NAMED parameters. A positional call through a positional seam
      // compiled but died at runtime with NoSuchMethodError on every launch
      // (found on the beta+47 emulator proof). The seam now mirrors the real
      // signature; this pins that the instances actually arrive.
      final methodChannel = MethodChannelService();
      final logRepository = LogRepository();
      MethodChannelService? seenMethodChannel;
      LogRepository? seenLogRepository;
      BootReport? seenBoot;
      await tester.pumpWidget(
        Bootstrapper(
          methodChannelService: methodChannel,
          logRepository: logRepository,
          providerFactory: ({
            required MethodChannelService methodChannelService,
            required LogRepository logRepository,
            BootReport? bootReport,
          }) async {
            seenMethodChannel = methodChannelService;
            seenLogRepository = logRepository;
            seenBoot = bootReport;
            return const <SingleChildWidget>[];
          },
          appBuilder: (context, providers) => const Directionality(
            textDirection: TextDirection.ltr,
            child: Text("APP READY"),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(identical(seenMethodChannel, methodChannel), isTrue);
      expect(identical(seenLogRepository, logRepository), isTrue);
      expect(seenBoot, isNotNull);
      expect(find.text("APP READY"), findsOneWidget);
    },
  );

  testWidgets(
    "the real app path installs the provider list above the tree",
    (tester) async {
      // Regression (beta+47 device proof): the real path (no appBuilder)
      // must wrap its tree in the factory's providers — without the wrap
      // the first context.read died with "Provider<AuthRepository> not
      // found" on every launch. With the list installed, the build gets
      // past AuthRepository and fails on the next provider the shell needs
      // (ThemeManager): that failure IS the proof the list arrived.
      await tester.pumpWidget(
        Bootstrapper(
          methodChannelService: MethodChannelService(),
          logRepository: LogRepository(),
          providerFactory: ({
            required MethodChannelService methodChannelService,
            required LogRepository logRepository,
            BootReport? bootReport,
          }) async => <SingleChildWidget>[
            ChangeNotifierProvider<AuthRepository>.value(
              value: MockAuthRepository(),
            ),
          ],
        ),
      );

      await tester.pump();
      final exception = tester.takeException();
      expect(exception, isNotNull);
      expect(exception.toString(), contains("ThemeManager"));
      expect(exception.toString(), isNot(contains("AuthRepository")));
    },
  );
}