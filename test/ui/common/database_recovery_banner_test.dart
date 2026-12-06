/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/services/database/database_recovery.dart';
import 'package:crossonic/ui/common/database_recovery_banner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// The recovery banner is the user-visible half of the DB recovery policy:
// when the app rebuilt (or could not rebuild) the database, the user sees
// what happened — never a hang, never instructions to clear storage.
void main() {
  setUp(() {
    DatabaseRecovery.instance.resetForTesting();
  });

  testWidgets('the banner stays hidden when the database opened normally', (
    tester,
  ) async {
    DatabaseRecovery.instance.record(
      const DatabaseRecoveryReport(
        outcome: DatabaseOpenOutcome.opened,
        attempts: 1,
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: DatabaseRecoveryBanner()));
    expect(find.textContaining('database'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the banner reports a rebuild and can be dismissed', (
    tester,
  ) async {
    DatabaseRecovery.instance.record(
      const DatabaseRecoveryReport(
        outcome: DatabaseOpenOutcome.rebuilt,
        attempts: 3,
        quarantineDetail: 'moved aside: crossonic_database.sqlite',
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: DatabaseRecoveryBanner()));
    expect(find.textContaining('rebuilt'), findsOneWidget);

    // the clear continue action acknowledges the recovery
    await tester.tap(find.text('Continue'));
    await tester.pump();
    expect(find.textContaining('rebuilt'), findsNothing);
  });

  testWidgets('the banner reports a complete failure', (tester) async {
    DatabaseRecovery.instance.record(
      const DatabaseRecoveryReport(
        outcome: DatabaseOpenOutcome.failed,
        attempts: 3,
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: DatabaseRecoveryBanner()));
    expect(find.textContaining('without it'), findsOneWidget);
  });

  testWidgets('the banner is hidden when no recovery ran yet', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DatabaseRecoveryBanner()));
    expect(find.textContaining('database'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}