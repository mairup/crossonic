/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// The first-run card on home that asks for a music folder. It is rendered
/// while [HomeViewModel.folderConfigured] is false; the rule itself lives in
/// the viewmodel, so the card only shows the picker and reports its result.
class FirstRunFolderCard extends StatelessWidget {
  const FirstRunFolderCard({super.key});

  Future<void> _pickFolder(BuildContext context) async {
    final result = await context.read<SyncViewModel>().pickFolder();
    if (!context.mounted) return;
    switch (result) {
      case Ok(value: true):
        toastResult(context, result, successMsg: "Scanning folder…");
      case Ok(value: false):
        break;
      case Err():
        toastResult(context, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Consumer<SyncViewModel>(
          builder: (context, viewModel, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Choose your music folder",
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  "Crossonic plays the music in a folder on this device. Pick "
                  "the folder your music lives in — no server is needed. You "
                  "can connect servers later in Settings.",
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                Button(
                  icon: Icons.folder_open,
                  enabled: !viewModel.busy,
                  onPressed: () => _pickFolder(context),
                  child: const Text("Choose folder"),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
