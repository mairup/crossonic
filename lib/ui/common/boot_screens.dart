/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/config/boot_report.dart';
import 'package:material_ui/material_ui.dart';

// The boot screens render before any MaterialApp exists, so they carry
// their own fixed colors instead of reading a theme.
const _background = Color(0xFF101014);
const _foreground = Color(0xFFE0E0E6);
const _monoStyle = TextStyle(
  fontFamily: 'monospace',
  fontSize: 12,
  height: 1.4,
  color: _foreground,
);

/// Shown while `createProviders` runs. It always carries text: a black
/// screen with no text must be impossible.
///
/// While every stage is still running it shows a minimal "Starting up"
/// indicator. As soon as a stage has failed or timed out — or the
/// first-frame watchdog ([BootReport.firstFrameTimeout]) has elapsed —
/// the stage report appears in a scrollable, selectable monospace box.
class StartupScreen extends StatelessWidget {
  final BootReport boot;

  /// Set by the first-frame watchdog: startup has not produced a frame of
  /// the real app within [BootReport.firstFrameTimeout], so the full
  /// stage report shows even without a failed stage.
  final bool slowBoot;

  const StartupScreen({super.key, required this.boot, this.slowBoot = false});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: boot,
      builder: (context, _) {
        final problems = boot.problems;
        final showReport = slowBoot || problems.isNotEmpty;
        // The boot screens render before any MaterialApp exists, so they
        // carry their own Directionality: RichText without one throws,
        // and a throwing startup screen is a black screen.
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Material(
            color: _background,
            child: SafeArea(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text(
                    "Crossonic",
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w300,
                      color: _foreground,
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (!showReport) ...[
                    const CircularProgressIndicator(
                      color: _foreground,
                      strokeWidth: 2,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      "Starting up\u2026",
                      style: TextStyle(color: _foreground),
                    ),
                  ] else ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        problems.isEmpty
                            ? "Starting up is taking longer than "
                                  "expected\u2026"
                            : "Starting up \u2014 some stages did not "
                                  "complete:",
                        style: const TextStyle(color: _foreground),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: SelectableText(
                          boot.describe(),
                          style: _monoStyle,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Shown when startup could not produce a provider list at all (a
/// repository constructor that threw, for example). The exception and the
/// stage report appear in a scrollable, selectable monospace box — never
/// a black screen with no text.
class BootErrorScreen extends StatelessWidget {
  final Object error;
  final StackTrace? stackTrace;
  final BootReport boot;

  const BootErrorScreen({
    super.key,
    required this.error,
    required this.boot,
    this.stackTrace,
  });

  @override
  Widget build(BuildContext context) {
    final buffer = StringBuffer()
      ..writeln("Crossonic could not start.")
      ..writeln()
      ..writeln(error.toString())
      ..writeln();
    final stack = stackTrace;
    if (stack != null) {
      buffer
        ..writeln(stack.toString())
        ..writeln();
    }
    final report = boot.describe();
    if (report.trim().isNotEmpty) {
      buffer
        ..writeln("Startup stages:")
        ..writeln(report);
    }
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Material(
        color: _background,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "Crossonic could not start",
                  style: TextStyle(fontSize: 20, color: _foreground),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      buffer.toString(),
                      style: _monoStyle,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The widget [ErrorWidget.builder] uses: the error text in a scrollable,
/// selectable box in release too, instead of the default error
/// placeholder. Installed by `main` so a build error can never turn into
/// a silent screen.
Widget bootErrorBox(FlutterErrorDetails details) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Material(
      color: _background,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: SelectableText(
            "ERROR\n\n${details.exception}\n\n${details.stack ?? ''}",
            style: _monoStyle,
          ),
        ),
      ),
    ),
  );
}