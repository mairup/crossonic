/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/utils/share_link.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

// share_plus does not re-export SharePlatform, so the fake has to reach
// through its platform interface.
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart'
    show SharePlatform;

// Captures what shareItem hands to the platform. Extends (not implements)
// SharePlatform so the plugin platform-interface token stays valid.
class _FakeSharePlatform extends SharePlatform {
  Object? error;
  final calls = <ShareParams>[];

  @override
  Future<ShareResult> share(ShareParams params) async {
    calls.add(params);
    if (error != null) throw error!;
    return ShareResult.unavailable;
  }
}

// Records Clipboard.setData calls forwarded through SystemChannels.platform
// and answers every other method with null so the plugin keeps running.
class _FakeClipboard {
  final texts = <String?>[];

  Future<Object?> handle(MethodCall call) async {
    if (call.method == 'Clipboard.setData') {
      texts.add((call.arguments as Map)['text'] as String?);
    }
    return null;
  }
}

void main() {
  const url = "https://music.example/song/s09";

  // SharePlus.instance captures SharePlatform.instance once, at first use, so
  // one fake has to serve every test in this file; installing a fresh one per
  // test would leave the later tests sharing against the first one.
  final sharePlatform = _FakeSharePlatform();
  late _FakeClipboard clipboard;
  late BuildContext captured;

  setUp(() {
    sharePlatform
      ..calls.clear()
      ..error = null;
    SharePlatform.instance = sharePlatform;
    clipboard = _FakeClipboard();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, clipboard.handle);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pumpContext(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
  }

  // The override has to be cleared before the test body returns: the test
  // binding asserts that every debug foundation var is unset when the body
  // ends, and tearDown runs after that check, so a platform left set here
  // fails the test it was driving.
  Future<void> runOn(
    TargetPlatform platform,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  // a web build cannot be simulated in a VM test (kIsWeb is a compile-time
  // false), so the Linux branch stands in for it: same code path.
  testWidgets('Linux copies the link and never touches the share sheet', (
    tester,
  ) async {
    await runOn(TargetPlatform.linux, () async {
      await pumpContext(tester);

      await shareItem(captured, url);
      await tester.pump();

      expect(clipboard.texts, [url]);
      expect(find.textContaining("Link copied"), findsOneWidget);
      expect(sharePlatform.calls, isEmpty);
    });
  });

  testWidgets('Android hands the link to the system share sheet', (
    tester,
  ) async {
    await runOn(TargetPlatform.android, () async {
      await pumpContext(tester);

      await shareItem(captured, url);
      await tester.pump();

      expect(sharePlatform.calls, hasLength(1));
      expect(sharePlatform.calls.single.text, url);
      expect(clipboard.texts, isEmpty);
    });
  });

  testWidgets('macOS hands the link to the system share sheet', (tester) async {
    await runOn(TargetPlatform.macOS, () async {
      await pumpContext(tester);

      await shareItem(captured, url);
      await tester.pump();

      expect(sharePlatform.calls, hasLength(1));
      expect(sharePlatform.calls.single.text, url);
      expect(clipboard.texts, isEmpty);
    });
  });

  testWidgets('a failed share sheet shows a toast instead of throwing', (
    tester,
  ) async {
    await runOn(TargetPlatform.android, () async {
      sharePlatform.error = Exception("Failed to launch mailto:...");
      await pumpContext(tester);

      await shareItem(captured, url);
      await tester.pump();

      expect(sharePlatform.calls, hasLength(1));
      expect(find.text("Could not share the link"), findsOneWidget);
    });
  });

  testWidgets('an empty link is a no-op', (tester) async {
    await runOn(TargetPlatform.android, () async {
      await pumpContext(tester);

      await shareItem(captured, "");
      await tester.pump();

      expect(sharePlatform.calls, isEmpty);
      expect(clipboard.texts, isEmpty);
      expect(find.textContaining("Link copied"), findsNothing);
      expect(find.text("Could not share the link"), findsNothing);
    });
  });
}
