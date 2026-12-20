/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/common/desktop_navigation_gestures.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Widget wrap({
    required VoidCallback onBack,
    required VoidCallback onForward,
    bool Function()? canGoBack,
    bool Function()? canGoForward,
    Widget? child,
  }) {
    return MaterialApp(
      home: DesktopNavigationGestures(
        onBack: onBack,
        onForward: onForward,
        canGoBack: canGoBack ?? () => true,
        canGoForward: canGoForward ?? () => true,
        child: Scaffold(
          body: Focus(
            autofocus: true,
            child: child ?? const Center(child: Text('Body')),
          ),
        ),
      ),
    );
  }

  group('DesktopNavigationGestures', () {
    testWidgets('mouse back and forward side buttons trigger navigation', (
      tester,
    ) async {
      var backCount = 0;
      var forwardCount = 0;

      await tester.pumpWidget(
        wrap(
          onBack: () => backCount++,
          onForward: () => forwardCount++,
        ),
      );

      final center = tester.getCenter(find.text('Body'));
      final backGesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kBackMouseButton,
      );
      await backGesture.down(center);
      await backGesture.up();
      await tester.pump();
      expect(backCount, 1);
      expect(forwardCount, 0);

      final forwardGesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kForwardMouseButton,
      );
      await forwardGesture.down(center);
      await forwardGesture.up();
      await tester.pump();
      expect(backCount, 1);
      expect(forwardCount, 1);
    });

    testWidgets('Alt+Left/Right and BrowserBack/Forward shortcuts work', (
      tester,
    ) async {
      var backCount = 0;
      var forwardCount = 0;

      await tester.pumpWidget(
        wrap(
          onBack: () => backCount++,
          onForward: () => forwardCount++,
        ),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(backCount, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(forwardCount, 1);

      await tester.sendKeyEvent(
        LogicalKeyboardKey.browserBack,
        platform: 'web',
      );
      await tester.pump();
      expect(backCount, 2);

      await tester.sendKeyEvent(
        LogicalKeyboardKey.browserForward,
        platform: 'web',
      );
      await tester.pump();
      expect(forwardCount, 2);
    });

    testWidgets('trackpad pan-zoom horizontal swipes trigger back and forward', (
      tester,
    ) async {
      var backCount = 0;
      var forwardCount = 0;

      await tester.pumpWidget(
        wrap(
          onBack: () => backCount++,
          onForward: () => forwardCount++,
        ),
      );

      final center = tester.getCenter(find.text('Body'));

      // Swipe right -> Back
      tester.binding.handlePointerEvent(
        PointerPanZoomStartEvent(position: center),
      );
      tester.binding.handlePointerEvent(
        PointerPanZoomUpdateEvent(
          position: center,
          pan: const Offset(110, 0),
          panDelta: const Offset(110, 0),
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);

      tester.binding.handlePointerEvent(
        PointerPanZoomEndEvent(position: center),
      );
      await tester.pump();
      expect(backCount, 1);
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

      // Wait out cooldown before testing forward.
      await tester.pump(const Duration(milliseconds: 400));

      // Swipe left -> Forward
      tester.binding.handlePointerEvent(
        PointerPanZoomStartEvent(position: center),
      );
      tester.binding.handlePointerEvent(
        PointerPanZoomUpdateEvent(
          position: center,
          pan: const Offset(-110, 0),
          panDelta: const Offset(-110, 0),
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);

      tester.binding.handlePointerEvent(
        PointerPanZoomEndEvent(position: center),
      );
      await tester.pump();
      expect(forwardCount, 1);
      expect(find.byIcon(Icons.arrow_forward_rounded), findsNothing);
    });

    testWidgets('Linux smooth horizontal scroll triggers back and forward', (
      tester,
    ) async {
      var backCount = 0;
      var forwardCount = 0;

      await tester.pumpWidget(
        wrap(
          onBack: () => backCount++,
          onForward: () => forwardCount++,
        ),
      );

      final center = tester.getCenter(find.text('Body'));

      // Negative scrollDelta.dx (natural swipe right) -> Back
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(-55, 0),
        ),
      );
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(-55, 0),
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 160));
      expect(backCount, 1);
      expect(forwardCount, 0);

      // Wait out cooldown, then test positive scrollDelta.dx -> Forward
      await tester.pump(const Duration(milliseconds: 400));
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(110, 0),
        ),
      );
      await tester.pump(const Duration(milliseconds: 160));
      expect(forwardCount, 1);
    });

    testWidgets('ignores horizontal scroll consumed by a horizontal ListView', (
      tester,
    ) async {
      var backCount = 0;
      var forwardCount = 0;

      await tester.pumpWidget(
        wrap(
          onBack: () => backCount++,
          onForward: () => forwardCount++,
          child: SizedBox(
            height: 200,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: 20,
              itemBuilder: (_, i) => SizedBox(
                width: 120,
                child: Center(child: Text('Item $i')),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(ListView));
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(120, 0),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(backCount, 0);
      expect(forwardCount, 0);
    });

    testWidgets('does not trigger or show indicator when disabled', (
      tester,
    ) async {
      var backCount = 0;
      var forwardCount = 0;

      await tester.pumpWidget(
        wrap(
          onBack: () => backCount++,
          onForward: () => forwardCount++,
          canGoBack: () => false,
          canGoForward: () => false,
        ),
      );

      final center = tester.getCenter(find.text('Body'));
      tester.binding.handlePointerEvent(
        PointerPanZoomStartEvent(position: center),
      );
      tester.binding.handlePointerEvent(
        PointerPanZoomUpdateEvent(
          position: center,
          pan: const Offset(120, 0),
          panDelta: const Offset(120, 0),
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

      tester.binding.handlePointerEvent(
        PointerPanZoomEndEvent(position: center),
      );
      await tester.pump();
      expect(backCount, 0);
      expect(forwardCount, 0);
    });
  });
}
