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
  /// waiting on it and continued. The underlying operation keeps running
  /// in the background: when it completes (or fails) afterwards, the
  /// record is folded back to [ok] (or [failed]) — a timed-out stage is
  /// not off for the session.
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

  /// True when the stage exceeded its timeout but the underlying operation
  /// kept running and settled afterwards; [BootReport.run] folded the
  /// result back into this record. The duration then spans the whole
  /// operation, timeout included.
  final bool completedLate;

  const BootStageRecord({
    required this.name,
    required this.status,
    required this.startedAt,
    this.endedAt,
    this.error,
    this.stackTrace,
    this.completedLate = false,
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
        if (completedLate) buffer.write(", completed after timeout");
      case BootStageStatus.failed:
        buffer.write(completedLate ? ": FAILED (after timeout)" : ": FAILED");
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
  // logic (see openDatabaseWithRecovery, whose overall budget is kept below
  // this backstop), and its first open attempt carries migration headroom
  // beyond the first-frame watchdog: an update's migration on a large
  // database must finish inside its own budget instead of being abandoned
  // and retried against the write lock it still holds. This is the outer
  // backstop only.
  static const Duration databaseTimeout = Duration(seconds: 60);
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
  /// on the stage, but it is NOT off for the session: the underlying
  /// future is never cancelled, and a background watch folds its result
  /// back into the record when it arrives — a stage that completes late
  /// turns [BootStageStatus.ok] again (and leaves [problems]), one that
  /// fails late turns [BootStageStatus.failed] with its error.
  Future<T?> run<T>(
    String name,
    Future<T> Function() body, {
    Duration timeout = defaultStageTimeout,
  }) async {
    _start(name);
    // body() may throw synchronously (a test seam or a non-async closure);
    // that failure belongs to the stage record, not to createProviders.
    final Future<T> future;
    try {
      future = body();
    } catch (e, st) {
      _update(name, BootStageStatus.failed, error: e, stackTrace: st);
      Log.error(
        "startup stage '$name' failed — continuing without it",
        e: e,
        st: st,
      );
      return null;
    }
    try {
      final result = await future.timeout(timeout);
      _update(name, BootStageStatus.ok);
      return result;
    } on TimeoutException catch (e, st) {
      _update(name, BootStageStatus.timedOut, error: e, stackTrace: st);
      Log.error(
        "startup stage '$name' timed out after ${timeout.inSeconds}s — "
        "continuing without it; the stage keeps running and its result "
        "is folded back when it arrives",
        e: e,
        st: st,
      );
      // A timed-out stage is not off for the session: the operation was
      // never cancelled, so a background watch folds its settled result
      // back into the record — ok brings the feature (and the report)
      // back, failed says so with its error.
      unawaited(
        future
            .then<void>((_) => _completeLate(name, BootStageStatus.ok))
            .catchError(
              (Object lateError, StackTrace lateStack) => _completeLate(
                name,
                BootStageStatus.failed,
                error: lateError,
                stackTrace: lateStack,
              ),
            ),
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

  /// One line: every stage with its state and duration. Logged once
  /// startup finishes, so a field report can answer "which stage was slow
  /// or missing" without a debug build.
  String describeOneLine() {
    return _stages.map((stage) {
      final duration = stage.duration;
      final ms = duration == null ? "" : " ${duration.inMilliseconds}ms";
      final late = stage.completedLate ? " late" : "";
      return "${stage.name}: ${stage.status.name}$late$ms";
    }).join(", ");
  }

  /// Folds the settled result of a timed-out stage's still-running
  /// operation back into its record. Only a record that is still
  /// [BootStageStatus.timedOut] is touched — a stage that already
  /// completed (or failed) through the normal path is left as it is.
  void _completeLate(
    String name,
    BootStageStatus status, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    for (var i = _stages.length - 1; i >= 0; i--) {
      final stage = _stages[i];
      if (stage.name == name && stage.status == BootStageStatus.timedOut) {
        _stages[i] = BootStageRecord(
          name: stage.name,
          status: status,
          startedAt: stage.startedAt,
          endedAt: DateTime.now(),
          error: error,
          stackTrace: stackTrace,
          completedLate: true,
        );
        if (status == BootStageStatus.ok) {
          Log.info(
            "startup stage '$name' completed after its timeout — the "
            "feature is available again",
          );
        } else {
          Log.error(
            "startup stage '$name' failed after its timeout",
            e: error,
            st: stackTrace,
          );
        }
        break;
      }
    }
    notifyListeners();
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