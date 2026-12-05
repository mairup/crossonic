/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/cover/cover_image_provider.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/ui/common/cover_art.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockCoverRepository extends Mock implements CoverRepository {}

/// Every cover on every platform goes through the one [CoverImageProvider]
/// (the web branch used to build a NetworkImage of its own), and a cover that
/// cannot be loaded falls back to the placeholder icon instead of leaving an
/// empty box.
void main() {
  setUpAll(() {
    Provider.debugCheckInvalidValueType = null;
  });

  late MockCoverRepository cover;

  setUp(() {
    cover = MockCoverRepository();
    when(() => cover.persistBytesInRow).thenReturn(false);
    // CoverArt reads the cover's generation from the repository on every
    // build; an unstubbed mock would return null and break the provider.
    when(() => cover.coverGeneration(any())).thenReturn(0);
  });

  Future<void> pumpCover(
    WidgetTester tester, {
    String? coverId,
    double size = 60,
  }) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Provider<CoverRepository>.value(
        value: cover,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: CoverArt(
                coverId: coverId,
                size: size,
                placeholderIcon: Icons.album,
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('a missing cover shows the placeholder without a fetch', (
    tester,
  ) async {
    await pumpCover(tester, coverId: null);

    expect(find.byIcon(Icons.album), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    verifyZeroInteractions(cover);
  });

  testWidgets('a cover resolves through the shared image provider', (
    tester,
  ) async {
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('no cover'));

    await pumpCover(tester, coverId: 'c1');

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<CoverImageProvider>());
    final provider = image.image as CoverImageProvider;
    expect(provider.coverId, 'c1');
    // a 60 px slot asks the server for the 64 px variant
    expect(provider.resolution, 64);
    // the decode cap is an Android/iOS concern; this host keeps the file size
    expect(provider.targetSize, isNull);

    await tester.pumpAndSettle();
  });

  testWidgets(
    'a rebuilt tile re-resolves when the generation of the cover changed',
    (tester) async {
      when(() => cover.loadCoverFile(any(), any()))
          .thenAnswer((_) async => throw Exception('no cover'));

      await pumpCover(tester, coverId: 'c1');
      final before =
          tester.widget<Image>(find.byType(Image)).image as CoverImageProvider;
      expect(before.generation, 0);

      // a scan replaced the artwork behind 'c1': putCover bumped the
      // generation and evicted the cached bytes. The tile rebuilds with the
      // repository's current generation, so the provider differs and Flutter's
      // Image re-resolves it instead of keeping the stale decoded frame.
      when(() => cover.coverGeneration('c1')).thenReturn(1);
      await pumpCover(tester, coverId: 'c1');
      final after =
          tester.widget<Image>(find.byType(Image)).image as CoverImageProvider;
      expect(after.generation, 1);
      expect(after, isNot(before));

      await tester.pumpAndSettle();
    },
  );

  testWidgets('a cover that fails to load falls back to the placeholder', (
    tester,
  ) async {
    when(() => cover.loadCoverFile(any(), any()))
        .thenAnswer((_) async => throw Exception('missing'));

    await pumpCover(tester, coverId: 'c1');
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.album), findsWidgets);
  });
}
