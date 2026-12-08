/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/common/dialogs/confirmation.dart';
import 'package:crossonic/ui/common/section_header.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

@RoutePage()
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});

  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  late final SyncViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = SyncViewModel(downloader: context.read());
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  /// Turning the favorites sync off deletes the files of songs that are only
  /// in the offline library because they are favorites, so it asks first; on
  /// then downloads every favorite song and asks nothing.
  Future<void> _setFavoritesDownload(BuildContext context, bool download) async {
    if (!download) {
      final confirmed = await ConfirmationDialog.showYesNo(
        context,
        message:
            "You won't be able to play your favorite songs offline anymore.",
      );
      if (!(confirmed ?? false) || !context.mounted) return;
    }
    final result = await _viewModel.setFavoritesDownload(download);
    if (!context.mounted) return;
    toastResult(
      context,
      result,
      successMsg: download ? "Scheduling downloads…" : null,
    );
  }

  Future<void> _updateQuality(BuildContext context, SyncQuality quality) async {
    final result = await _viewModel.updateQuality(quality);
    if (!context.mounted) return;
    toastResult(context, result, successMsg: "Scheduling downloads…");
  }

  Future<void> _pickFolder(BuildContext context) async {
    final result = await _viewModel.pickFolder();
    if (!context.mounted) return;
    switch (result) {
      case Ok(value: true):
        toastResult(context, result, successMsg: "Sync folder updated");
      case Ok(value: false):
        break;
      case Err():
        toastResult(context, result);
    }
  }

  Future<void> _resetDefaults(BuildContext context) async {
    final confirmed = await ConfirmationDialog.showYesNo(
      context,
      title: "Reset to defaults?",
      message: "Resets sync quality, folder, and favorites sync.",
    );
    if (!(confirmed ?? false) || !context.mounted) return;
    final result = await _viewModel.resetDefaults();
    if (!context.mounted) return;
    toastResult(context, result, successMsg: "Sync settings reset");
  }

  /// Forgetting the link drops only the folder's server binding: the files
  /// stay, and the next sync downloads what it cannot match again.
  Future<void> _forgetFolderLink(BuildContext context) async {
    final confirmed = await ConfirmationDialog.showYesNo(
      context,
      title: "Forget server link?",
      message:
          "The sync folder keeps its files, but the next sync will download songs again instead of matching them.",
    );
    if (!(confirmed ?? false) || !context.mounted) return;
    await _viewModel.forgetFolderLink();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final helpStyle = theme.textTheme.bodySmall!.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) {
        final progress = _viewModel.progress;
        return Scaffold(
          appBar: AppBar(
            title: const Text("Local Synchronization"),
            actions: [
              if (_viewModel.localSyncSupported)
                IconButton(
                  tooltip: "Reset to defaults",
                  icon: const Icon(Icons.settings_backup_restore),
                  onPressed:
                      !_viewModel.busy && _viewModel.hasCustomSettings
                          ? () => _resetDefaults(context)
                          : null,
                ),
            ],
          ),
          body: !_viewModel.localSyncSupported
              ? SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      "Local sync is only available in the native app.",
                      style: helpStyle,
                    ),
                  ),
                )
              : SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      spacing: 12,
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text("Sync favorite songs"),
                          value: _viewModel.favoritesDownload,
                          onChanged:
                              _viewModel.busy
                                  ? null
                                  : (value) =>
                                      _setFavoritesDownload(context, value),
                        ),
                        if (_viewModel.status != SyncStatus.hidden) ...[
                          const SectionHeader(text: "Sync status"),
                          Text(
                            switch (_viewModel.status) {
                              SyncStatus.hidden => "",
                              SyncStatus.syncing =>
                                "Syncing ${progress.downloaded} / ${progress.total}",
                              SyncStatus.paused =>
                                "Paused (${progress.remaining} remaining)",
                              SyncStatus.complete =>
                                progress.total == 1
                                    ? "1 song synced"
                                    : "${progress.total} songs synced",
                            },
                            style: helpStyle,
                          ),
                          LinearProgressIndicator(
                            value: progress.downloaded / progress.total,
                          ),
                          // the song in flight, named from the metadata the
                          // sync cached; a song whose row is missing has no
                          // name to show
                          if (progress.target != null)
                            Text(
                              [
                                progress.target!.title,
                                progress.target!.artist,
                              ].where((s) => s.isNotEmpty).join(' - '),
                              style: helpStyle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (progress.failed > 0)
                            Text(
                              "${progress.failed} failed",
                              style: helpStyle,
                            ),
                        ],
                        const SectionHeader(text: "Sync quality"),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<SyncQuality>(
                            segments: const [
                              ButtonSegment(
                                value: SyncQuality.best,
                                label: Text("Original"),
                              ),
                              ButtonSegment(
                                value: SyncQuality.compressed,
                                label: Text("Compressed"),
                              ),
                            ],
                            selected: {_viewModel.syncQuality},
                            onSelectionChanged:
                                _viewModel.busy
                                    ? null
                                    : (selection) => _updateQuality(
                                          context,
                                          selection.first,
                                        ),
                          ),
                        ),
                        const SectionHeader(text: "Sync folder"),
                        Row(
                          spacing: 12,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Text(
                                _viewModel.syncFolderDisplay,
                                style: helpStyle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Button(
                              outlined: true,
                              icon: Icons.folder_open,
                              enabled: !_viewModel.busy,
                              onPressed: () => _pickFolder(context),
                              child: const Text("Choose"),
                            ),
                          ],
                        ),
                        if (_viewModel.movingFolder)
                          const LinearProgressIndicator(),
                        // the server this folder was synced from: the binding
                        // the sync matches cached files against
                        if (_viewModel.linkedServerName != null)
                          Row(
                            spacing: 12,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Text(
                                  "Linked to ${_viewModel.linkedServerName}",
                                  style: helpStyle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Button(
                                outlined: true,
                                enabled: !_viewModel.busy,
                                onPressed: () => _forgetFolderLink(context),
                                child: const Text("Forget link"),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
        );
      },
    );
  }
}
