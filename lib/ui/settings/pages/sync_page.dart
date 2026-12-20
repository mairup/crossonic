/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/ui/common/dialogs/confirmation.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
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

  Future<void> _setFavoriteAlbumsDownload(
    BuildContext context,
    bool download,
  ) async {
    if (!download) {
      final confirmed = await ConfirmationDialog.showYesNo(
        context,
        message:
            "You won't be able to play your favorite albums offline anymore.",
      );
      if (!(confirmed ?? false) || !context.mounted) return;
    }
    final result = await _viewModel.setFavoriteAlbumsDownload(download);
    if (!context.mounted) return;
    toastResult(
      context,
      result,
      successMsg: download ? "Scheduling downloads…" : null,
    );
  }

  Future<void> _setSyncOnMobileData(BuildContext context, bool allow) async {
    final result = await _viewModel.setSyncOnMobileData(allow);
    if (!context.mounted) return;
    toastResult(context, result);
  }

  Future<void> _updateQuality(BuildContext context, SyncQuality quality) async {
    if (_viewModel.syncQuality == quality) return;
    final result = await _viewModel.updateQuality(quality);
    if (!context.mounted) return;
    toastResult(context, result, successMsg: "Scheduling downloads…");
  }

  Future<void> _resetDefaults(BuildContext context) async {
    final confirmed = await ConfirmationDialog.showYesNo(
      context,
      title: "Reset to defaults?",
      message: "Resets sync quality, favorites sync, and mobile data settings.",
    );
    if (!(confirmed ?? false) || !context.mounted) return;
    final result = await _viewModel.resetDefaults();
    if (!context.mounted) return;
    toastResult(context, result, successMsg: "Sync settings reset");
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
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      "Local sync is only available in the native app.",
                      style: helpStyle,
                    ),
                  ),
                )
              : SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 20,
                          children: [
                            if (_viewModel.status != SyncStatus.hidden)
                              _SettingsGroup(
                                title: "Sync status",
                                children: [
                                  _SyncStatusBody(
                                    status: _viewModel.status,
                                    progress: progress,
                                  ),
                                ],
                              ),
                            _SettingsGroup(
                              title: "Offline content",
                              children: [
                                SwitchListTile(
                                  secondary: const Icon(Icons.favorite_outline),
                                  title: const Text("Sync favorite songs"),
                                  subtitle: const Text(
                                    "Keep starred tracks available offline",
                                  ),
                                  value: _viewModel.favoritesDownload,
                                  onChanged: _viewModel.busy
                                      ? null
                                      : (value) =>
                                            _setFavoritesDownload(context, value),
                                ),
                                const Divider(),
                                SwitchListTile(
                                  secondary: const Icon(Icons.album_outlined),
                                  title: const Text("Sync favorite albums"),
                                  subtitle: const Text(
                                    "Keep starred releases available offline",
                                  ),
                                  value: _viewModel.favoriteAlbumsDownload,
                                  onChanged: _viewModel.busy
                                      ? null
                                      : (value) => _setFavoriteAlbumsDownload(
                                          context,
                                          value,
                                        ),
                                ),
                              ],
                            ),
                            _SettingsGroup(
                              title: "Network",
                              children: [
                                SwitchListTile(
                                  secondary: const Icon(Icons.cell_tower),
                                  title: const Text("Sync on mobile data"),
                                  subtitle: const Text(
                                    "Allow background downloads when off Wi-Fi",
                                  ),
                                  value: _viewModel.syncOnMobileData,
                                  onChanged: _viewModel.busy
                                      ? null
                                      : (value) =>
                                            _setSyncOnMobileData(context, value),
                                ),
                              ],
                            ),
                            _SettingsGroup(
                              title: "Sync quality",
                              children: [
                                _QualityOptionTile(
                                  title: "Original",
                                  subtitle: "Lossless or source file from server",
                                  selected:
                                      _viewModel.syncQuality ==
                                      SyncQuality.best,
                                  enabled: !_viewModel.busy,
                                  onTap: () =>
                                      _updateQuality(context, SyncQuality.best),
                                ),
                                const Divider(),
                                _QualityOptionTile(
                                  title: "Compressed",
                                  subtitle: "320 kbps MP3 for smaller storage",
                                  selected:
                                      _viewModel.syncQuality ==
                                      SyncQuality.compressed,
                                  enabled: !_viewModel.busy,
                                  onTap: () => _updateQuality(
                                    context,
                                    SyncQuality.compressed,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
        );
      },
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _SettingsGroup({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text(
            title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Card(
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ],
    );
  }
}

class _SyncStatusBody extends StatelessWidget {
  final SyncStatus status;
  final SyncProgress progress;

  const _SyncStatusBody({required this.status, required this.progress});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final helpStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final (icon, label) = switch (status) {
      SyncStatus.hidden => (Icons.sync, ""),
      SyncStatus.syncing => (
        Icons.sync,
        "Syncing ${progress.downloaded} / ${progress.total}",
      ),
      SyncStatus.paused => (
        Icons.pause_circle_outline,
        "Paused (${progress.remaining} remaining)",
      ),
      SyncStatus.complete => (
        Icons.cloud_done_outlined,
        progress.total == 1 ? "1 song synced" : "${progress.total} songs synced",
      ),
    };
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Row(
            spacing: 10,
            children: [
              Icon(icon, size: 20, color: theme.colorScheme.primary),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (progress.failed > 0)
                Text(
                  "${progress.failed} failed",
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
            ],
          ),
          LinearProgressIndicator(value: progress.downloaded / progress.total),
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
        ],
      ),
    );
  }
}

class _QualityOptionTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _QualityOptionTile({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      enabled: enabled,
      selected: selected,
      selectedTileColor: theme.colorScheme.secondaryContainer.withValues(
        alpha: 0.45,
      ),
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: selected
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
      ),
      title: Text(
        title,
        style: theme.textTheme.bodyLarge?.copyWith(
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      subtitle: Text(subtitle),
      onTap: enabled ? onTap : null,
    );
  }
}
