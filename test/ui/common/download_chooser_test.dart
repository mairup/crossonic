/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/ui/common/download_chooser.dart';
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _flacChoice = DownloadChoice(
  format: DownloadFormat.flac,
  mode: DownloadMode.plain,
  params: {},
  extension: ".flac",
  sizeBytes: 3 * 1024 * 1024,
  sizeIsEstimate: false,
);

const _mp3Choice = DownloadChoice(
  format: DownloadFormat.mp3,
  mode: DownloadMode.stream,
  params: {"format": "mp3", "maxBitRate": "320"},
  extension: ".mp3",
  sizeBytes: 1024 * 1024,
  sizeIsEstimate: true,
);

const _choices = [_flacChoice, _mp3Choice];

class _FakeTransfer {
  final List<DownloadChoice> calls = [];
  Result<String> Function(int call)? resultFor;

  /// When set, every transfer stays in flight until the test completes it.
  Completer<Result<String>>? inFlight;

  Future<Result<String>> call(
    DownloadChoice choice, {
    DownloadProgress? onProgress,
    DownloadCancellation? cancellation,
  }) async {
    calls.add(choice);
    final inFlight = this.inFlight;
    if (inFlight != null) return inFlight.future;
    return resultFor?.call(calls.length) ?? const Result.ok("");
  }
}

void main() {
  void setSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<Future<DownloadChoice?>> open(
    WidgetTester tester,
    _FakeTransfer transfer, {
    Offset? cursor,
  }) async {
    late Future<DownloadChoice?> result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    result = DownloadChooser.show(
                      context,
                      title: "Song",
                      choices: _choices,
                      transfer: transfer.call,
                      cursor: cursor,
                    );
                  },
                  child: const Text("open"),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets("wide shows equal boxes with labels and size hints side by "
      "side", (tester) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer();
    await open(tester, transfer);

    final flac = find.text("FLAC");
    final mp3 = find.text("MP3");
    expect(flac, findsOneWidget);
    expect(mp3, findsOneWidget);
    expect(find.text("3.0 MB"), findsOneWidget);
    expect(find.text("≈1.0 MB"), findsOneWidget);

    final flacRect = tester.getRect(flac);
    final mp3Rect = tester.getRect(mp3);
    expect(mp3Rect.center.dy, flacRect.center.dy);
    expect(mp3Rect.center.dx, isNot(flacRect.center.dx));
  });

  testWidgets("narrow stacks the choices", (tester) async {
    setSize(tester, const Size(400, 800));
    final transfer = _FakeTransfer();
    await open(tester, transfer);

    final flac = find.text("FLAC");
    final mp3 = find.text("MP3");
    expect(flac, findsOneWidget);
    expect(mp3, findsOneWidget);

    final flacRect = tester.getRect(flac);
    final mp3Rect = tester.getRect(mp3);
    expect(mp3Rect.center.dy, greaterThan(flacRect.center.dy));
  });

  testWidgets("tapping MP3 transfers it and resolves with it", (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer();
    final result = await open(tester, transfer);

    await tester.tap(find.text("MP3"));
    await tester.pumpAndSettle();

    expect(transfer.calls.single, _mp3Choice);
    expect(await result, _mp3Choice);
  });

  testWidgets("a failure shows the message and Retry runs again", (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer()
      ..resultFor = (call) => call == 1
          ? const Result.error(AppException("boom"))
          : const Result.ok("");
    final result = await open(tester, transfer);

    await tester.tap(find.text("FLAC"));
    await tester.pumpAndSettle();

    expect(find.text("boom"), findsOneWidget);

    await tester.tap(find.text("Retry"));
    await tester.pumpAndSettle();

    expect(transfer.calls.length, 2);
    expect(await result, _flacChoice);
  });

  testWidgets("the idle card has a close button that dismisses it", (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer();
    final result = await open(tester, transfer);

    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(await result, isNull);
  });

  testWidgets("the narrow sheet closes through the same button", (
    tester,
  ) async {
    setSize(tester, const Size(400, 800));
    final transfer = _FakeTransfer();
    final result = await open(tester, transfer);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(await result, isNull);
  });

  testWidgets("no close button while a transfer is in flight, Cancel is", (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer()..inFlight = Completer<Result<String>>();
    await open(tester, transfer);

    await tester.tap(find.text("FLAC"));
    await tester.pump();

    expect(find.byIcon(Icons.close), findsNothing);
    expect(find.text("Cancel"), findsOneWidget);

    transfer.inFlight!.complete(const Result.ok(""));
    await tester.pumpAndSettle();
  });

  testWidgets("a cursor places the card centred under the pointer", (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer();
    await open(tester, transfer, cursor: const Offset(400, 300));

    final rect = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is ConstrainedBox && w.constraints.maxWidth == 420,
      ),
    );
    expect(rect.center.dx, closeTo(400, 2));
    expect(rect.top, closeTo(300 + 12, 1));
  });

  testWidgets("a cursor near the right edge and the bottom keeps the card on "
      "screen", (tester) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer();
    await open(tester, transfer, cursor: const Offset(1190, 790));

    final rect = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is ConstrainedBox && w.constraints.maxWidth == 420,
      ),
    );
    expect(rect.left, greaterThanOrEqualTo(8));
    expect(rect.right, lessThanOrEqualTo(1200 - 8));
    expect(rect.top, greaterThanOrEqualTo(8));
    expect(rect.bottom, lessThanOrEqualTo(800 - 8));
  });

  Future<Future<DownloadChoice?>> openSaving(
    WidgetTester tester,
    _FakeTransfer transfer,
  ) async {
    late Future<DownloadChoice?> result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    result = DownloadChooser.showSaving(
                      context,
                      title: "Song",
                      choices: const [_mp3Choice],
                      transfer: transfer.call,
                    );
                  },
                  child: const Text("open"),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text("open"));
    // no settle: the transfer is in flight and its bar is indeterminate
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    return result;
  }

  testWidgets("a single choice starts on open and keeps showing the transfer", (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer()..inFlight = Completer<Result<String>>();
    final result = await openSaving(tester, transfer);

    // no box to press: the transfer runs from the moment the card is up
    expect(transfer.calls.single, _mp3Choice);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text("Cancel"), findsOneWidget);
    expect(find.byIcon(Icons.close), findsNothing);

    transfer.inFlight!.complete(const Result.ok(""));
    await tester.pumpAndSettle();
    expect(await result, _mp3Choice);
  });

  testWidgets("cancelling a single-choice save closes it with nothing saved", (
    tester,
  ) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer()..inFlight = Completer<Result<String>>();
    final result = await openSaving(tester, transfer);

    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();

    // there is no choice left to offer after a cancel: the card is gone
    expect(find.text("Cancel"), findsNothing);
    expect(await result, isNull);
  });

  testWidgets("a failed single-choice save offers the retry", (tester) async {
    setSize(tester, const Size(1200, 800));
    final transfer = _FakeTransfer()
      ..resultFor = (_) => const Result.error(AppException("server said no"));
    await openSaving(tester, transfer);

    expect(find.text("server said no"), findsOneWidget);
    expect(find.text("Retry"), findsOneWidget);

    await tester.tap(find.text("Retry"));
    await tester.pumpAndSettle();
    expect(transfer.calls.length, 2);
  });
}
