/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:flutter/foundation.dart';

/// The state of one startup stage in the [BootReport].
enum BootStageStatus {
  /// the stage is running right now
  running,

  /// the stage completed successfully
  ok,

  /// the stage threw; startup continued without it
  failed,

  /// the stage did not complete within its timeout; startup stopped
  /// waiting on it and continued. The underlying operation may still be
  /// running, but nothing waits for it anymore.
  timedOut,
}

@immutable
class BootStageRecord {
  final String name;
  final BootStageStatus status;
  final DateTime startedAt;
  final DateTime? endedAt;
  final Object? error;
  final StackTrace? stackTrace;

  const BootStageRecord({
    required this.name,
    required this.status,
    required this.startedAt,
    this.endedAt,
    this.error,
    this.stackTrace,
  });

  Duration? get duration => endedAt?.difference(startedAt);

  /// One line of the boot stage report. Failed and timed-out stages carry
  /// their exception text, so the "Starting up" screen can show what went
  /// wrong without reading the persisted log.
  String get summary {
    final buffer = StringBuffer(name);
    switch (status) {
      case BootStageStatus.running:
        buffer.write(": running");
      case BootStageStatus.ok:
        final d = duration;
        buffer.write(d == null ? ": ok" : ": ok (${d.inMilliseconds} ms)");
      case BootStageStatus.failed:
        buffer.write(": FAILED");
      case BootStageStatus.timedOut:
        buffer.write(": TIMED OUT");
    }
    final error = this.error;
    if (error != null) buffer.write("\n$error");
    return buffer.toString();
  }
}

/// Records the state of every startup stage so a slow or failing startup
/// becomes visible instead of a black screen.
///
/// The report is a [ChangeNotifier] so the startup screen rebuilds as
/// stages complete, fail, or time out. [run] is the guarded entry point
/// used by `createProviders`: it records the stage, applies a timeout,
/// and swallows both exceptions and timeouts, so one broken stage
/// degrades its feature instead of preventing the first frame.
class BootReport extends ChangeNotifier {
  BootReport();

  /// The report the app uses; tests construct their own.
  static final BootReport instance = BootReport();

  // Stage timeouts (card scope 3). Stages without an entry of their own
  // get [defaultStageTimeout].
  static const Duration firstFrameTimeout = Duration(seconds: 15);
  static const Duration authTimeout = Duration(seconds: 20);
  static const Duration downloaderTimeout = Duration(seconds: 15);
  static const Duration queueTimeout = Duration(seconds: 10);
  static const Duration favoritesTimeout = Duration(seconds: 10);
  // The database stage carries its own bounded retry + quarantine + rebuild
  // logic (see openDatabaseWithRecovery); this is the outer backstop only.
  static const Duration databaseTimeout = Duration(seconds: 50);
  static const Duration defaultStageTimeout = Duration(seconds: 10);

  final List<BootStageRecord> _stages = [];

  bool _firstFrameBuilt = false;
  Object? _fatalError;
  StackTrace? _fatalStackTrace;

  List<BootStageRecord> get stages => List.unmodifiable(_stages);

  /// Stages that failed or timed out. Running stages are not problems by
  /// themselves; the first-frame watchdog escalates the report when a
  /// stage runs too long.
  List<BootStageRecord> get problems =>
      _stages
          .where(
            (s) =>
                s.status == BootStageStatus.failed ||
                s.status == BootStageStatus.timedOut,
          )
          .toList();

  bool get firstFrameBuilt => _firstFrameBuilt;

  /// An error that kept the provider list from being built at all (a
  /// repository constructor that threw, for example). The bootstrapper
  /// shows it on the fatal error screen instead of a black screen.
  Object? get fatalError => _fatalError;

  StackTrace? get fatalStackTrace => _fatalStackTrace;

  bool get hasFatalError => _fatalError != null;

  @visibleForTesting
  void resetForTesting() {
    _stages.clear();
    _firstFrameBuilt = false;
    _fatalError = null;
    _fatalStackTrace = null;
    notifyListeners();
  }

  /// Runs [body] as a named startup stage.
  ///
  /// The stage is recorded with its start time. If [body] throws or
  /// exceeds [timeout], the failure is logged, the record is marked, and
  /// `null` is returned — startup continues. On timeout we stop waiting
  /// on the stage; the underlying future is not cancelled, its result may
  /// still arrive, but nothing waits for it.
  Future<T?> run<T>(
    String name,
    Future<T> Function() body, {
    Duration timeout = defaultStageTimeout,
  }) async {
    _start(name);
    try {
      final result = await body().timeout(timeout);
      _update(name, BootStageStatus.ok);
      return result;
    } on TimeoutException catch (e, st) {
      _update(name, BootStageStatus.timedOut, error: e, stackTrace: st);
      Log.error(
        "startup stage '$name' timed out after ${timeout.inSeconds}s — "
        "continuing without it",
        e: e,
        st: st,
      );
      return null;
    } catch (e, st) {
      _update(name, BootStageStatus.failed, error: e, stackTrace: st);
      Log.error(
        "startup stage '$name' failed — continuing without it",
        e: e,
        st: st,
      );
      return null;
    }
  }

  /// Marks the app's first frame as built. The first-frame watchdog uses
  /// this to decide whether the startup screen escalates to the full
  /// stage report.
  void markFirstFrameBuilt() {
    if (_firstFrameBuilt) return;
    _firstFrameBuilt = true;
    notifyListeners();
  }

  /// Records an error that kept startup from producing a provider list at
  /// all. Shown on the fatal error screen; logged as fatal.
  void setFatalError(Object error, StackTrace stackTrace) {
    _fatalError = error;
    _fatalStackTrace = stackTrace;
    Log.fatal("fatal startup error", e: error, st: stackTrace);
    notifyListeners();
  }

  /// The full report as text: every stage with its state, plus the fatal
  /// error if there is one. Used for the log and the error screen.
  String describe() {
    final buffer = StringBuffer();
    for (final stage in _stages) {
      buffer.writeln(stage.summary);
    }
    final fatal = _fatalError;
    if (fatal != null) {
      buffer.writeln("fatal: $fatal");
    }
    return buffer.toString();
  }

  void _start(String name) {
    _stages.add(
      BootStageRecord(
        name: name,
        status: BootStageStatus.running,
        startedAt: DateTime.now(),
      ),
    );
    notifyListeners();
  }

  void _update(
    String name,
    BootStageStatus status, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    for (var i = _stages.length - 1; i >= 0; i--) {
      final stage = _stages[i];
      if (stage.name == name && stage.status == BootStageStatus.running) {
        _stages[i] = BootStageRecord(
          name: stage.name,
          status: status,
          startedAt: stage.startedAt,
          endedAt: DateTime.now(),
          error: error ?? stage.error,
          stackTrace: stackTrace ?? stage.stackTrace,
        );
        break;
      }
    }
    notifyListeners();
  }
}