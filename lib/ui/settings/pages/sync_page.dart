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
import 'package:crossonic/ui/common/section_header.dart';
import 'package:crossonic/ui/settings/pages/sync_viewmodel.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';

@RoutePage()
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});

  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  late final SyncViewModel _viewModel;
  final _folderFormKey = GlobalKey<FormBuilderState>();

  /// The folder the field was last set to from the model. The page rebuilds on
  /// every sync progress notification, and pushing the model's folder into the
  /// field on each of those would wipe what the user is typing, so the field
  /// is only touched when the folder itself changed (picker, apply, reset).
  String? _shownFolder;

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

  /// Applies the path in the folder field. The field catches the obvious
  /// mistake (not a full path); the downloader validates what only the
  /// filesystem can answer (a folder that must be created, a folder that is
  /// not writable) and reports that as the toast.
  Future<void> _applyFolder(BuildContext context) async {
    final field = _folderFormKey.currentState?.fields["folder"];
    if (field == null || !field.validate()) return;
    final result = await _viewModel.updateFolder(field.value as String? ?? "");
    if (!context.mounted) return;
    toastResult(context, result, successMsg: "Sync folder updated");
  }

  /// Opens the platform's folder picker and applies the choice. A closed
  /// dialog is no action, so there is nothing to report on success: the page
  /// shows the path the model now has.
  Future<void> _pickFolder(BuildContext context) async {
    final result = await _viewModel.pickFolder();
    if (!context.mounted) return;
    toastResult(context, result);
  }

  /// Moves the library back to the app's own folder.
  Future<void> _resetFolder(BuildContext context) async {
    final result = await _viewModel.resetFolder();
    if (!context.mounted) return;
    toastResult(context, result, successMsg: "Using the app's own folder");
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final helpStyle = theme.textTheme.bodySmall!.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Scaffold(
      appBar: AppBar(title: const Text("Local Synchronization")),
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          if (!_viewModel.localSyncSupported) {
            return Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                "Songs are kept offline in the native app. A browser has no offline library, so there is nothing to set here.",
                style: helpStyle,
              ),
            );
          }
          final progress = _viewModel.progress;
          // the field shows the folder the model has once the folder itself
          // changed: a change made through the picker lands after the field was
          // built, and a progress notification must not wipe what the user is
          // typing
          if (_viewModel.syncFolder != _shownFolder) {
            _shownFolder = _viewModel.syncFolder;
            if (_shownFolder != null) {
              _folderFormKey.currentState?.fields["folder"]?.didChange(
                _shownFolder,
              );
            }
          }
          return SingleChildScrollView(
            padding: const EdgeInsets.all(8),
            child: Column(
              spacing: 12,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(text: "Favorite songs"),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text("Keep favorite songs offline"),
                  subtitle: Text(
                    "Downloads every song you star and keeps it on this device. A song you unstar is removed from the offline library again.",
                    style: helpStyle,
                  ),
                  value: _viewModel.favoritesDownload,
                  onChanged: (value) => _setFavoritesDownload(context, value),
                ),
                if (_viewModel.status != SyncStatus.hidden) ...[
                  const SectionHeader(text: "Background sync"),
                  Text(
                    switch (_viewModel.status) {
                      SyncStatus.hidden => "",
                      SyncStatus.syncing =>
                        "Syncing ${progress.downloaded} of ${progress.total} songs",
                      SyncStatus.paused =>
                        "Sync paused - ${progress.remaining} songs not downloaded yet",
                      SyncStatus.complete =>
                        "All ${progress.total} songs saved offline",
                    },
                    style: helpStyle,
                  ),
                  LinearProgressIndicator(
                    value: progress.downloaded / progress.total,
                  ),
                  // the song in flight, named from the metadata the sync
                  // cached; a song whose row is missing has no name to show
                  if (progress.target != null)
                    Text(
                      "Now: ${[progress.target!.title, progress.target!.artist]
                              .where((s) => s.isNotEmpty)
                              .join(' - ')}",
                      style: helpStyle,
                    ),
                  if (progress.failed > 0)
                    Text(
                      switch (progress.failed) {
                        1 => "1 song failed. It will be tried again later.",
                        _ =>
                          "${progress.failed} songs failed. They will be tried again later.",
                      },
                      style: helpStyle,
                    ),
                ],
                const SectionHeader(text: "Sync quality"),
                DropdownMenu<SyncQuality>(
                  onSelected: (value) async {
                    if (value == null) return;
                    final result = await _viewModel.updateQuality(value);
                    if (!context.mounted) return;
                    toastResult(
                      context,
                      result,
                      successMsg: "Scheduling downloads…",
                    );
                  },
                  expandedInsets: EdgeInsets.zero,
                  initialSelection: _viewModel.syncQuality,
                  requestFocusOnTap: false,
                  enableSearch: false,
                  label: const Text("Quality of synced songs"),
                  dropdownMenuEntries: SyncQuality.values
                      .map(
                        (quality) => DropdownMenuEntry(
                          value: quality,
                          label: switch (quality) {
                            SyncQuality.best => "Best available quality",
                            SyncQuality.compressed => "Compressed MP3",
                          },
                        ),
                      )
                      .toList(),
                ),
                Text(
                  switch (_viewModel.syncQuality) {
                    SyncQuality.best =>
                      "Songs are saved in the format they are on the server. FLAC stays lossless, which takes the most space.",
                    SyncQuality.compressed =>
                      "Songs are saved as MP3, transcoded by the server at up to 320 kbps. This takes much less space. A song that is already MP3 is kept as it is, and a low-bitrate song is never made bigger.",
                  },
                  style: helpStyle,
                ),
                Text(
                  "Changing this re-downloads the songs in your offline library in the format you choose. Files you saved individually are not touched.",
                  style: helpStyle,
                ),
                const SectionHeader(text: "Sync folder"),
                Text(
                  _viewModel.syncFolder == null
                      ? "Synced songs are stored in the app's own folder."
                      : "Synced songs are stored in:\n${_viewModel.syncFolder}",
                  style: helpStyle,
                ),
                FormBuilder(
                  key: _folderFormKey,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  child: Column(
                    spacing: 8,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FormBuilderTextField(
                        name: "folder",
                        autocorrect: false,
                        enableSuggestions: false,
                        initialValue: _viewModel.syncFolder ?? "",
                        decoration: const InputDecoration(
                          labelText: "Folder for synced songs",
                          border: OutlineInputBorder(),
                        ),
                        onTapOutside: (event) {
                          FocusManager.instance.primaryFocus?.unfocus();
                        },
                        onSubmitted: (_) => _applyFolder(context),
                        validator: (value) =>
                            value == null ||
                            value.trim().isEmpty ||
                            !path.isAbsolute(value.trim())
                            ? "Enter a full path"
                            : null,
                      ),
                      Row(
                        spacing: 8,
                        children: [
                          FilledButton(
                            onPressed: () => _applyFolder(context),
                            child: const Text("Apply"),
                          ),
                          // Android and iOS have no folder picker the app can
                          // write to: their picker hands back a content URI,
                          // so there the path field is the only control
                          if (_viewModel.folderPickerSupported)
                            OutlinedButton(
                              onPressed: () => _pickFolder(context),
                              child: const Text("Change folder…"),
                            ),
                          if (!_viewModel.syncFolderIsDefault)
                            OutlinedButton(
                              onPressed: () => _resetFolder(context),
                              child: const Text("Use default location"),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                Text(
                  "Changing this moves the songs already synced to the new folder. Files you saved individually are not touched."
                  "${defaultTargetPlatform == TargetPlatform.android ? " On this device the folder must be inside the app's own storage." : ""}",
                  style: helpStyle,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
