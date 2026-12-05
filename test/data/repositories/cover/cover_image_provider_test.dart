/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crossonic/data/repositories/cover/cover_connectivity.dart';
import 'package:crossonic/data/repositories/cover/cover_image_provider.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockCoverRepository extends Mock implements CoverRepository {}

class _FakeConnectivity implements ConnectivitySource {
  final StreamController<List<ConnectivityResult>> _controller =
      StreamController.broadcast();

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _controller.stream;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => const [
    ConnectivityResult.none,
  ];

  void emit(List<ConnectivityResult> result) => _controller.add(result);
}

final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockCoverRepository repository;
  late _FakeConnectivity connectivity;
  late CoverRetryBus bus;

  setUp(() {
    repository = MockCoverRepository();
    connectivity = _FakeConnectivity();
    bus = CoverRetryBus(connectivity);
    when(() => repository.retryBus).thenReturn(bus);
    when(() => repository.persistBytesInRow).thenReturn(false);
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() {
    bus.dispose();
  });

  Future<Object> resolveError(CoverImageProvider provider) {
    final completer = Completer<Object>();
    provider
        .resolve(ImageConfiguration.empty)
        .addListener(
          ImageStreamListener(
            (_, _) => completer.completeError("expected the load to fail"),
            onError: (error, _) => completer.complete(error),
          ),
        );
    return completer.future;
  }

  test("providers that differ only in generation are not equal", () {
    // Image.didUpdateWidget re-resolves only on !=, so a provider whose
    // generation changed is what makes a tile pick up replaced bytes.
    final first = CoverImageProvider(
      repository,
      coverId: "cover",
      resolution: 256,
    );
    final sameGeneration = CoverImageProvider(
      repository,
      coverId: "cover",
      resolution: 256,
    );
    final bumped = CoverImageProvider(
      repository,
      coverId: "cover",
      resolution: 256,
      generation: 1,
    );
    expect(first, sameGeneration);
    expect(first, isNot(bumped));
    expect(first.hashCode, isNot(bumped.hashCode));
  });

  test("a failed load is evicted from the image cache and retried", () async {
    when(() => repository.loadCoverFile(any(), any()))
        .thenThrow(Exception("offline"));
    final provider = CoverImageProvider(
      repository,
      coverId: "cover",
      resolution: 256,
    );

    await resolveError(provider);
    await Future.delayed(Duration.zero);

    expect(
      PaintingBinding.instance.imageCache.statusForKey(provider).untracked,
      isTrue,
    );

    await resolveError(provider);

    verify(() => repository.loadCoverFile("cover", 256)).called(2);
  });

  test("two completers for the same cover do not clobber each other's retry bus entry", () async {
    when(() => repository.persistBytesInRow).thenReturn(true);
    var online = false;
    var loads = 0;
    when(() => repository.loadCoverBytes("same", 256)).thenAnswer((_) async {
      loads++;
      if (!online) return null;
      return _pngBytes;
    });

    final provider = CoverImageProvider(
      repository,
      coverId: "same",
      resolution: 256,
    );
    final decode = PaintingBinding.instance.instantiateImageCodecWithSize;

    // Create two distinct completers for the exact same CoverImageProvider.
    final completer1 = provider.loadImage(provider, decode);
    final listener1 = ImageStreamListener((_, _) {}, onError: (_, _) {});
    completer1.addListener(listener1);

    final secondImage = Completer<ImageInfo>();
    final completer2 = provider.loadImage(provider, decode);
    final listener2 = ImageStreamListener((info, _) {
      if (!secondImage.isCompleted) secondImage.complete(info);
    }, onError: (_, _) {});
    completer2.addListener(listener2);
    await Future.delayed(Duration.zero);
    expect(loads, 2);

    // Disposing the first completer triggers onDisposed() immediately and
    // must NOT unregister the second completer's retry entry.
    completer1.removeListener(listener1);

    online = true;
    connectivity.emit([ConnectivityResult.wifi]);
    final info = await secondImage.future;
    expect(info.image.width, 1);
    expect(loads, 3);

    info.dispose();
    completer2.removeListener(listener2);
  });

  test(
    "disposing a completer while loading fails does not register on retry bus",
    () async {
      when(() => repository.persistBytesInRow).thenReturn(true);
      final pending = Completer<Uint8List?>();
      var loads = 0;
      when(() => repository.loadCoverBytes("gone", 256)).thenAnswer((_) {
        loads++;
        return pending.future;
      });

      final provider = CoverImageProvider(
        repository,
        coverId: "gone",
        resolution: 256,
      );
      final completer = provider.loadImage(
        provider,
        PaintingBinding.instance.instantiateImageCodecWithSize,
      );
      final listener = ImageStreamListener((_, _) {}, onError: (_, _) {});
      completer.addListener(listener);
      // Removing the sole listener disposes the completer synchronously.
      completer.removeListener(listener);

      pending.completeError(Exception("late offline error"));
      await Future.delayed(Duration.zero);

      connectivity.emit([ConnectivityResult.wifi]);
      await Future.delayed(Duration.zero);
      expect(loads, 1, reason: "disposed completer must never re-register");
    },
  );

  test(
    "disposing a completer before bytes arrive does not emit or leak",
    () async {
      when(() => repository.persistBytesInRow).thenReturn(true);
      final pending = Completer<Uint8List?>();
      when(() => repository.loadCoverBytes("late-ok", 256))
          .thenAnswer((_) => pending.future);

      final provider = CoverImageProvider(
        repository,
        coverId: "late-ok",
        resolution: 256,
      );
      var frames = 0;
      final completer = provider.loadImage(
        provider,
        PaintingBinding.instance.instantiateImageCodecWithSize,
      );
      final listener = ImageStreamListener((info, _) {
        frames++;
        info.dispose();
      }, onError: (_, _) {});
      completer.addListener(listener);
      completer.removeListener(listener);

      pending.complete(_pngBytes);
      await Future.delayed(const Duration(milliseconds: 50));

      expect(frames, 0);
    },
  );
}
