/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/services/database/database_recovery.dart';
import 'package:material_ui/material_ui.dart';

/// Dismissible top banner that tells the user when database recovery ran
/// ([DatabaseOpenOutcome.rebuilt]) or failed completely
/// ([DatabaseOpenOutcome.failed]).
///
/// Recovery is something the app does FOR the user: the banner reports what
/// happened and what they may have to redo (sign in, sync). It never asks
/// the user to clear storage or touch the device settings by hand.
class DatabaseRecoveryBanner extends StatefulWidget {
  const DatabaseRecoveryBanner({super.key});

  @override
  State<DatabaseRecoveryBanner> createState() => _DatabaseRecoveryBannerState();
}

class _DatabaseRecoveryBannerState extends State<DatabaseRecoveryBanner> {
  bool _dismissed = false;

  @override
  Widget build(BuildContext context) {
    final report = DatabaseRecovery.instance.report;
    if (_dismissed || report == null || !report.needsAttention) {
      return const SizedBox.shrink();
    }
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.errorContainer,
      elevation: 2,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
          child: Row(
            children: [
              Icon(
                Icons.warning,
                color: colorScheme.onErrorContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  report.userMessage,
                  style: TextStyle(color: colorScheme.onErrorContainer),
                ),
              ),
              // The clear continue action: acknowledging the banner is how
              // the user moves on with the re-synced library.
              TextButton(
                onPressed: () => setState(() => _dismissed = true),
                style: TextButton.styleFrom(
                  foregroundColor: colorScheme.onErrorContainer,
                ),
                child: const Text("Continue"),
              ),
            ],
          ),
        ),
      ),
    );
  }
}