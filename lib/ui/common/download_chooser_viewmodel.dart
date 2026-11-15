/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

enum DownloadChooserPhase { idle, saving, done, error }

/// Runs one transfer for the chooser and exposes its state: idle → saving →
/// done, or saving → error (retry re-enters saving for the same choice). Cancel
/// aborts the transfer and returns the chooser to idle with nothing saved.
typedef DownloadTransfer = Future<Result<String>> Function(
  DownloadChoice choice, {
  DownloadProgress? onProgress,
  DownloadCancellation? cancellation,
});

class DownloadChooserViewModel extends ChangeNotifier {
  DownloadChooserViewModel({
    required this.title,
    required this.choices,
    required this.transfer,
  });

  final String title;
  final List<DownloadChoice> choices;
  final DownloadTransfer transfer;

  DownloadChooserPhase _phase = DownloadChooserPhase.idle;
  DownloadChoice? _choice;
  String? _errorMessage;
  String? _savedLabel;
  int _receivedBytes = 0;
  int? _totalBytes;
  DownloadCancellation? _cancellation;
  bool _disposed = false;

  DownloadChooserPhase get phase => _phase;

  /// The choice being saved / last tried.
  DownloadChoice? get choice => _choice;

  /// The real message, already user-facing.
  String? get errorMessage => _errorMessage;

  /// [DownloadChoice.label] after done.
  String? get savedLabel => _savedLabel;

  /// 0..1, null when the size is unknown.
  double? get progress {
    final total = _totalBytes;
    if (total == null || total <= 0) return null;
    return (_receivedBytes / total).clamp(0.0, 1.0);
  }

  int get receivedBytes => _receivedBytes;

  int? get totalBytes => _totalBytes;

  Future<void> save(DownloadChoice choice) async {
    final cancellation = DownloadCancellation();
    _cancellation = cancellation;
    _choice = choice;
    _phase = DownloadChooserPhase.saving;
    _errorMessage = null;
    _savedLabel = null;
    _receivedBytes = 0;
    _totalBytes = null;
    _notify();

    void onProgress(int received, int? total) {
      _receivedBytes = received;
      _totalBytes = total;
      _notify();
    }

    final result = await transfer(
      choice,
      onProgress: onProgress,
      cancellation: cancellation,
    );

    if (_cancellation != cancellation) return;
    _cancellation = null;

    switch (result) {
      case Ok():
        _phase = DownloadChooserPhase.done;
        _savedLabel = choice.label;
      case Err(:final error):
        if (error is CanceledException) {
          _phase = DownloadChooserPhase.idle;
        } else {
          _phase = DownloadChooserPhase.error;
          _errorMessage = _messageFor(error);
        }
    }
    _notify();
  }

  /// [save] the last tried choice again.
  Future<void> retry() async {
    final choice = _choice;
    if (choice == null) return;
    await save(choice);
  }

  /// Aborts the transfer and returns the chooser to idle with nothing saved.
  void cancel() {
    _cancellation?.cancel();
    _cancellation = null;
    _phase = DownloadChooserPhase.idle;
    _notify();
  }

  /// error → idle.
  void dismissError() {
    _phase = DownloadChooserPhase.idle;
    _errorMessage = null;
    _notify();
  }

  String _messageFor(Exception error) {
    return switch (error) {
      AppException(:final message) when message.isNotEmpty => message,
      ConnectionException() => "Failed to contact server",
      ServerException(:final statusCode) => "Server error (HTTP $statusCode)",
      _ => error.toString(),
    };
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancellation?.cancel();
    _cancellation = null;
    super.dispose();
  }
}
