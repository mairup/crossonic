/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/common/menu_button.dart';
import 'package:crossonic/ui/common/sync_menu_option.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// The Sync entry is ONE builder shared by song rows, album and artist rows and
// cover tiles, the album and artist page headers, playlists, and the
// now-playing menu. These tests pin the behavior every context inherits: the
// label pair, the icon pair, the enable toast, and the removal confirmation.
// The per-context legs live with their own widgets, because what each context
// can sync is a different request.

void main() {
  late int taps;

  setUp(() => taps = 0);

  Future<Result<void>> toggle() async {
    taps++;
    return const Result.ok(null);
  }

  Future<void> pumpMenu(
    WidgetTester tester, {
    required bool synced,
    String? removalMessage,
  }) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => MenuButton(
                options: [
                  syncMenuOption(
                    context,
                    synced: synced,
                    displayName: 'Album',
                    onToggle: toggle,
                    removalMessage: removalMessage,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
  }

  testWidgets('an offline target asks for Sync with the outlined icon',
      (tester) async {
    await pumpMenu(tester, synced: false);
    await openMenu(tester);

    expect(find.text('Sync'), findsOneWidget);
    expect(find.text('Synced'), findsNothing);
    expect(find.byIcon(Icons.download_for_offline_outlined), findsOneWidget);

    await tester.tap(find.text('Sync'));
    await tester.pump();

    expect(taps, 1);
    expect(find.text("Syncing 'Album'…"), findsOneWidget);
  });

  testWidgets('a synced target reads Synced and its removal stays silent',
      (tester) async {
    await pumpMenu(tester, synced: true);
    await openMenu(tester);

    expect(find.text('Synced'), findsOneWidget);
    expect(find.text('Sync'), findsNothing);
    expect(find.byIcon(Icons.download_for_offline), findsOneWidget);

    await tester.tap(find.text('Synced'));
    await tester.pump();

    expect(taps, 1);
    expect(find.text("Syncing 'Album'…"), findsNothing);
  });

  testWidgets('removing a collection that can leave the library confirms first',
      (tester) async {
    const message = "You won't be able to play this playlist offline anymore.";
    await pumpMenu(tester, synced: true, removalMessage: message);
    await openMenu(tester);

    await tester.tap(find.text('Synced'));
    await tester.pumpAndSettle();

    expect(find.text(message), findsOneWidget);
    expect(taps, 0);

    // declining keeps the request
    await tester.tap(find.text('No'));
    await tester.pumpAndSettle();
    expect(taps, 0);

    // confirming runs the toggle
    await openMenu(tester);
    await tester.tap(find.text('Synced'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('a target with no confirmation runs on one press',
      (tester) async {
    await pumpMenu(tester, synced: true);
    await openMenu(tester);

    await tester.tap(find.text('Synced'));
    await tester.pump();

    expect(find.text('Are you sure?'), findsNothing);
    expect(taps, 1);
  });
}
