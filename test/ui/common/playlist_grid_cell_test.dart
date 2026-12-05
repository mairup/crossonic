/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/ui/common/playlist_grid_cell.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

// A downloaded playlist is the same action as Sync: its `download` flag feeds
// the offline library. The tile therefore carries the shared Sync / Synced
// entry, not the old "Download" / "Remove Download" labels, so the two shapes
// cannot read as two different features.

class MockCoverRepository extends Mock implements CoverRepository {}

void main() {
  late MockCoverRepository cover;
  late int taps;

  setUp(() {
    cover = MockCoverRepository();
    // CoverArt reads the cover generation on every build; an
    // unstubbed mock would return null and break the provider.
    when(() => cover.coverGeneration(any())).thenReturn(0);
    taps = 0;
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));
  });

  Future<Result<void>> toggle() async {
    taps++;
    return const Result.ok(null);
  }

  Future<void> pumpCell(WidgetTester tester, {required bool download}) async {
    // a grid tile is laid out to a fixed extent; an unconstrained cell
    // overflows the test viewport and its cover menu never renders
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Provider<CoverRepository>.value(
        value: cover,
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 240,
              height: 320,
              child: PlaylistGridCell(
                id: 'pl-1',
                name: 'Mix',
                extraInfo: ['Songs: 3'],
                coverId: 'c',
                download: download,
                onPlay: () {},
                onToggleDownload: toggle,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<List<String>> openMenu(WidgetTester tester) async {
    // a tile carries no on-cover 3-dot button: its menu opens on the
    // long-press gesture that ContextMenuInkWell answers; the title is a
    // Text.rich so the gesture is taken on the cell itself
    await tester.longPress(find.byType(PlaylistGridCell));
    await tester.pumpAndSettle();
    return find
        .byType(Text)
        .evaluate()
        .map((e) => (e.widget as Text).data)
        .whereType<String>()
        .toList();
  }

  testWidgets('an undownloaded playlist tile asks for Sync', (tester) async {
    await pumpCell(tester, download: false);

    final titles = await openMenu(tester);

    expect(titles.contains('Sync'), true);
    expect(titles.contains('Synced'), false);
    // the labels the tile used to carry are gone: one action, one name
    expect(titles.contains('Download'), false);
    expect(titles.contains('Remove Download'), false);

    // the tile's own toggle is the callback, so the playlist request stays the
    // path that writes the library
    await tester.tap(find.text('Sync'));
    await tester.pump();
    expect(taps, 1);
    // the toggle is awaited before the toast: one pump flushes it, the next
    // builds the snack bar
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text("Syncing 'Mix'…"), findsOneWidget);
  });

  testWidgets('a downloaded playlist tile reads Synced', (tester) async {
    await pumpCell(tester, download: true);

    final titles = await openMenu(tester);

    expect(titles.contains('Synced'), true);
    expect(titles.contains('Sync'), false);
    expect(titles.contains('Remove Download'), false);
  });
}
