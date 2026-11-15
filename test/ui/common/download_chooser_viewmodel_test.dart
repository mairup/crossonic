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
import 'package:crossonic/ui/common/download_chooser_viewmodel.dart';
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';

const _flacChoice = DownloadChoice(
  format: DownloadFormat.flac,
  mode: DownloadMode.plain,
  params: {},
  extension: ".flac",
  sizeBytes: 1000,
  sizeIsEstimate: false,
);

const _mp3Choice = DownloadChoice(
  format: DownloadFormat.mp3,
  mode: DownloadMode.stream,
  params: {"format": "mp3", "maxBitRate": "320"},
  extension: ".mp3",
  sizeBytes: 500,
  sizeIsEstimate: true,
);

DownloadChooserViewModel _buildViewModel(DownloadTransfer transfer) =>
    DownloadChooserViewModel(
      title: "Song",
      choices: const [_flacChoice, _mp3Choice],
      transfer: transfer,
    );

void main() {
  test("save moves idle -> saving -> done with progress and label", () async {
    final progressEvents = <double?>[];
    late DownloadChooserViewModel vm;

    Future<Result<String>> transfer(
      DownloadChoice choice, {
      DownloadProgress? onProgress,
      DownloadCancellation? cancellation,
    }) async {
      onProgress?.call(0, 1000);
      progressEvents.add(vm.progress);
      onProgress?.call(500, 1000);
      progressEvents.add(vm.progress);
      onProgress?.call(1000, 1000);
      progressEvents.add(vm.progress);
      return const Result.ok("");
    }

    vm = _buildViewModel(transfer);
    expect(vm.phase, DownloadChooserPhase.idle);

    final future = vm.save(_flacChoice);
    expect(vm.phase, DownloadChooserPhase.saving);
    await future;

    expect(progressEvents, [0.0, 0.5, 1.0]);
    expect(vm.phase, DownloadChooserPhase.done);
    expect(vm.savedLabel, "FLAC");
    expect(vm.choice, _flacChoice);
    expect(vm.errorMessage, isNull);
  });

  test("error then retry succeeds", () async {
    var calls = 0;

    Future<Result<String>> transfer(
      DownloadChoice choice, {
      DownloadProgress? onProgress,
      DownloadCancellation? cancellation,
    }) async {
      calls++;
      if (calls == 1) return const Result.error(AppException("boom"));
      return const Result.ok("");
    }

    final vm = _buildViewModel(transfer);

    await vm.save(_mp3Choice);
    expect(vm.phase, DownloadChooserPhase.error);
    expect(vm.errorMessage, "boom");

    final future = vm.retry();
    expect(vm.phase, DownloadChooserPhase.saving);
    await future;

    expect(calls, 2);
    expect(vm.phase, DownloadChooserPhase.done);
    expect(vm.savedLabel, "MP3 320");
  });

  test("server error formats the status code", () async {
    Future<Result<String>> transfer(
      DownloadChoice choice, {
      DownloadProgress? onProgress,
      DownloadCancellation? cancellation,
    }) async => const Result.error(ServerException(401));

    final vm = _buildViewModel(transfer);
    await vm.save(_flacChoice);

    expect(vm.phase, DownloadChooserPhase.error);
    expect(vm.errorMessage, "Server error (HTTP 401)");
  });

  test("cancel returns to idle without a saved label", () async {
    Future<Result<String>> transfer(
      DownloadChoice choice, {
      DownloadProgress? onProgress,
      DownloadCancellation? cancellation,
    }) async {
      final completer = Completer<void>();
      cancellation?.bind(completer.complete);
      await completer.future;
      return const Result.error(CanceledException());
    }

    final vm = _buildViewModel(transfer);
    final future = vm.save(_flacChoice);
    expect(vm.phase, DownloadChooserPhase.saving);

    vm.cancel();
    await future;

    expect(vm.phase, DownloadChooserPhase.idle);
    expect(vm.savedLabel, isNull);
    expect(vm.errorMessage, isNull);
  });

  test("dismissError returns to idle", () async {
    Future<Result<String>> transfer(
      DownloadChoice choice, {
      DownloadProgress? onProgress,
      DownloadCancellation? cancellation,
    }) async => const Result.error(AppException("boom"));

    final vm = _buildViewModel(transfer);
    await vm.save(_flacChoice);
    expect(vm.phase, DownloadChooserPhase.error);

    vm.dismissError();
    expect(vm.phase, DownloadChooserPhase.idle);
    expect(vm.errorMessage, isNull);
  });
}
