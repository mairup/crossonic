/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:isolate';

import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/logger/log.dart';

/// One file to read tags from. Plain and sendable: the worker isolate
/// re-opens the file from [path] itself.
class ScanJob {
  final int index;
  final String path;
  final bool wantCover;

  const ScanJob({
    required this.index,
    required this.path,
    this.wantCover = true,
  });
}

/// The outcome of one [ScanJob]: [tags] when the file parsed, [error] when
/// the file itself failed to parse. Exactly one of the two is set.
class ScanJobResult {
  final int index;
  final LocalTags? tags;
  final String? error;

  const ScanJobResult({required this.index, this.tags, this.error});
}

/// A long-lived isolate that reads audio tags (and embedded cover art) off
/// the UI isolate.
///
/// The scan loop submits one job at a time and awaits its result; the wire
/// protocol is a batch ([ScanJob] list in, [ScanJobResult] list out, matched
/// by index) so a pipelined caller can keep several jobs in flight. The
/// worker only ever touches `dart:io` and the tag parser — no plugins, no
/// bindings.
///
/// Resilience contract (the scan must never stall on the worker):
/// - a job that does not answer within [jobTimeout] is failed;
/// - a dead or unanswerable worker is restarted once;
/// - after a failed restart [fellBack] is true and [read] answers null, so
///   the caller falls back to its inline reader for the rest of the pass.
///
/// [read] answers null for worker-level hiccups (timeout, restart, dispose);
/// a null answer never means "the file is bad" — the caller re-reads inline.
class ScanWorker {
  ScanWorker({this.jobTimeout = const Duration(seconds: 30)});

  /// How long one job may take before it is failed and the worker restarted.
  final Duration jobTimeout;

  Isolate? _isolate;
  ReceivePort? _receivePort;
  ReceivePort? _exitPort;
  SendPort? _workerSend;
  StreamSubscription<dynamic>? _receiveSub;
  StreamSubscription<dynamic>? _exitSub;
  Future<void>? _startFuture;
  final _pending = <int, Completer<ScanJobResult?>>{};
  var _nextIndex = 0;
  var _restarts = 0;
  var _disposed = false;
  bool _fellBack = false;

  /// Whether the worker gave up and the caller must read tags inline.
  bool get fellBack => _fellBack;

  /// Spawns the worker isolate and waits for its handshake. Idempotent while
  /// a worker is up or starting.
  Future<void> start() {
    if (_disposed || _isolate != null) return Future.value();
    final existing = _startFuture;
    if (existing != null) return existing;
    final future = _startInternal();
    _startFuture = future;
    future.whenComplete(() {
      if (identical(_startFuture, future)) _startFuture = null;
    });
    return future;
  }

  Future<void> _startInternal() async {
    final receivePort = ReceivePort();
    final exitPort = ReceivePort();
    _receivePort = receivePort;
    _exitPort = exitPort;
    final handshake = Completer<SendPort>();
    _receiveSub = receivePort.listen((message) {
      if (message is SendPort) {
        if (!handshake.isCompleted) handshake.complete(message);
        return;
      }
      if (message is List<ScanJobResult>) {
        _deliver(message);
      }
    });
    _exitSub = exitPort.listen((_) {
      // If the worker exits unexpectedly while jobs are waiting, unblock them
      // right away instead of sitting until jobTimeout.
      if (!handshake.isCompleted) {
        handshake.completeError(
          StateError('scan worker exited before completing handshake'),
        );
      }
      _failAllPending(null);
    });
    try {
      final isolate = await Isolate.spawn(
        _entryPoint,
        receivePort.sendPort,
        onExit: exitPort.sendPort,
        errorsAreFatal: false,
        debugName: 'CrossonicScanWorker',
      );
      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
        await _teardown();
        return;
      }
      _isolate = isolate;
      _workerSend = await handshake.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () =>
            throw StateError('scan worker did not complete its handshake'),
      );
      if (_disposed) {
        await _teardown();
      }
    } catch (_) {
      await _teardown();
      rethrow;
    }
  }

  /// Submits [path] for tag reading and awaits the result.
  ///
  /// Answers null when the worker is unavailable (fell back, disposed) or the
  /// job timed out; the caller then reads the file inline. A non-null result
  /// with [ScanJobResult.error] set means the file itself failed to parse in
  /// the worker.
  Future<ScanJobResult?> read(String path, {bool wantCover = true}) async {
    if (_disposed || _fellBack) return null;
    if (_isolate == null) {
      try {
        await start();
      } catch (e, st) {
        Log.debug('scan worker: could not start, falling back', e: e, st: st);
        _fellBack = true;
        return null;
      }
    }
    final send = _workerSend;
    if (send == null || _disposed) return null;
    final job = ScanJob(
      index: _nextIndex++,
      path: path,
      wantCover: wantCover,
    );
    final completer = Completer<ScanJobResult?>();
    _pending[job.index] = completer;
    try {
      send.send([job]);
    } catch (e) {
      _pending.remove(job.index);
      Log.debug('scan worker: send failed, restarting', e: e);
      await _restart();
      return null;
    }
    try {
      return await completer.future.timeout(jobTimeout);
    } on TimeoutException {
      Log.debug('scan worker: job ${job.index} timed out, restarting');
      _pending.remove(job.index);
      await _restart();
      return null;
    }
  }

  void _deliver(List<ScanJobResult> results) {
    for (final result in results) {
      final completer = _pending.remove(result.index);
      if (completer != null && !completer.isCompleted) {
        completer.complete(result);
      }
    }
  }

  /// Kills the current isolate (if any) and spawns a fresh one once, failing
  /// every job still in flight. After one failed restart the worker stays
  /// down for the rest of the pass.
  Future<void> _restart() async {
    if (_disposed) return;
    if (_restarts >= 1) {
      Log.debug('scan worker: restart budget spent, falling back inline');
      _fellBack = true;
      _failAllPending(null);
      await _teardown();
      return;
    }
    _restarts++;
    _failAllPending(null);
    await _teardown();
    try {
      await start();
    } catch (e, st) {
      Log.debug('scan worker: restart failed, falling back', e: e, st: st);
      _fellBack = true;
    }
  }

  void _failAllPending(ScanJobResult? result) {
    final pending = Map.of(_pending);
    _pending.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) completer.complete(result);
    }
  }

  Future<void> _teardown() async {
    final isolate = _isolate;
    _isolate = null;
    _workerSend = null;
    if (isolate != null) {
      isolate.kill(priority: Isolate.beforeNextEvent);
    }
    await _receiveSub?.cancel();
    _receiveSub = null;
    _receivePort?.close();
    _receivePort = null;
    await _exitSub?.cancel();
    _exitSub = null;
    _exitPort?.close();
    _exitPort = null;
  }

  /// Shuts the worker down. Nothing runs past a finished scan.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _failAllPending(null);
    await _teardown();
  }
}

/// The worker isolate's entry point: [toMain] is the main isolate's port.
/// Jobs arrive as `List<ScanJob>`, results leave as `List<ScanJobResult>`.
void _entryPoint(SendPort toMain) {
  final receivePort = ReceivePort();
  toMain.send(receivePort.sendPort);
  receivePort.listen((message) {
    if (message is! List<ScanJob>) return;
    final outcomes = <ScanJobResult>[];
    for (final job in message) {
      try {
        outcomes.add(
          ScanJobResult(
            index: job.index,
            tags: readLocalTagsFromFile(job.path, wantCover: job.wantCover),
          ),
        );
      } catch (e) {
        outcomes.add(ScanJobResult(index: job.index, error: '$e'));
      }
    }
    toMain.send(outcomes);
  });
}