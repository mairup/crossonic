/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/config/boot_report.dart';
import 'package:crossonic/config/bootstrapper.dart';
import 'package:crossonic/data/repositories/logger/log_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/database/database_recovery.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:crossonic/ui/common/database_recovery_banner.dart';
import 'package:drift/drift.dart' show LazyDatabase;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/single_child_widget.dart';

// Card t_5f283df8: the Loading/startup splash must never be the terminal
// state when the database fails. Whatever the failure mode, the database
// stage ends in a bounded recovery run, the real app renders, and the
// recovery banner — with its explicit Continue action — replaces the
// splash as the user's next state.
//
// The failure modes' file-level behavior (real quarantine, fresh rebuild)
// is locked in db_failure_modes_test.dart; here the openers are injected
// so the widget contract is tested under fake async without real I/O.

/// A database whose open fails with [error] — the shape drift surfaces for
/// a corrupt file, a refused downgrade or a throwing migration.
Database failingDatabaseWith(Object error) => Database(
  LazyDatabase(() async => throw error),
);

void main() {
  setUp(() {
    DatabaseRecovery.instance.resetForTesting();
    BootReport.instance.resetForTesting();
  });

  /// Boots the app with the real database-stage wiring (guarded run around
  /// [openDatabaseWithRecovery]) and an opener that fails with [error] on
  /// the first attempts — the rebuild succeeds, like the real quarantine
  /// path does once the broken file is moved aside.
  Future<void> pumpRecoveryBoot(WidgetTester tester, Object error) async {
    var created = 0;
    await tester.pumpWidget(
      Bootstrapper(
        methodChannelService: MethodChannelService(),
        logRepository: LogRepository(),
        providerFactory: ({
          required MethodChannelService methodChannelService,
          required LogRepository logRepository,
          BootReport? bootReport,
        }) async {
          // exactly the createProviders wiring: the recovery wrapper is
          // internally bounded and never throws, so the stage completes
          await bootReport!.run(
            "database",
            () => openDatabaseWithRecovery(
              createDatabase: () {
                created++;
                if (created <= 2) return failingDatabaseWith(error);
                return Database(NativeDatabase.memory());
              },
              quarantine: (name) async => 'moved aside',
              backoff: Duration.zero,
              maxAttempts: 2,
            ),
          );
          return const <SingleChildWidget>[];
        },
        // mirrors the MainApp placement: the banner rides on top of the
        // real app tree
        appBuilder: (context, providers) => const Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: [
              Center(child: Text("APP READY")),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: DatabaseRecoveryBanner(),
              ),
            ],
          ),
        ),
      ),
    );

    // first frame: the startup splash is showing — a transient state
    expect(find.textContaining("Starting up"), findsOneWidget);

    // the database stage completes in recovery: the splash is replaced by
    // the real app with the recovery banner — never a hang on the splash
    await tester.pump();
    await tester.pumpAndSettle();
    expect(
      find.textContaining("Starting up"),
      findsNothing,
      reason: 'the splash is the terminal state — recovery never surfaced',
    );
    expect(find.text("APP READY"), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  testWidgets('a corrupt file ends past the splash in the recovery banner', (
    tester,
  ) async {
    await pumpRecoveryBoot(tester, StateError('file is not a database'));

    expect(find.textContaining('rebuilt'), findsOneWidget);
    // the clear continue action acknowledges the recovery
    await tester.tap(find.text('Continue'));
    await tester.pump();
    expect(find.textContaining('rebuilt'), findsNothing);
    expect(find.text("APP READY"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unknown schema version ends past the splash in the banner', (
    tester,
  ) async {
    // drift's refused-downgrade message, the shape a future-version
    // database produces on open
    await pumpRecoveryBoot(
      tester,
      StateError(
        'runMigrationSteps was asked to downgrade from versions 99 to 19. '
        'Migration steps can only upgrade.',
      ),
    );

    expect(find.textContaining('rebuilt'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await tester.pump();
    expect(find.textContaining('rebuilt'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a throwing migration ends past the splash in the banner', (
    tester,
  ) async {
    // the typed DatabaseMigrationError's toString shape: the version range
    // it ran plus the underlying cause
    await pumpRecoveryBoot(
      tester,
      StateError(
        'Database migration 14→19 failed: Bad state: No element',
      ),
    );

    expect(find.textContaining('rebuilt'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await tester.pump();
    expect(find.textContaining('rebuilt'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}