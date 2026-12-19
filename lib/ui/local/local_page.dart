/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/ui/common/album_grid_cell.dart';
import 'package:crossonic/ui/common/artist_grid_cell.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/common/refresh_scroll_view.dart';
import 'package:crossonic/ui/common/section_header.dart';
import 'package:crossonic/ui/common/song_list_sliver.dart';
import 'package:crossonic/ui/local/local_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

@RoutePage()
class LocalPage extends StatefulWidget {
  const LocalPage({super.key});

  @override
  State<LocalPage> createState() => _LocalPageState();
}

class _LocalPageState extends State<LocalPage> {
  late final LocalViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = LocalViewModel(
      localLibrary: context.read(),
      subsonicRepository: context.read(),
    );
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _pickFolder(BuildContext context) async {
    final result = await _viewModel.pickFolder();
    if (!context.mounted) return;
    switch (result) {
      case Ok(value: true):
        toastResult(context, result, successMsg: "Local music folder updated");
      case Ok(value: false):
        break;
      case Err():
        toastResult(context, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      child: ListenableBuilder(
        listenable: _viewModel,
        builder: (context, _) {
          if (!_viewModel.hasFolder) {
            return _buildSetupPrompt(context, theme);
          }
          return RefreshScrollView(
            onRefresh: _viewModel.refresh,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _viewModel.folderDisplay,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: "Rescan folder",
                        icon: const Icon(Icons.refresh),
                        onPressed: _viewModel.busy || _viewModel.scanning
                            ? null
                            : _viewModel.refresh,
                      ),
                      IconButton(
                        tooltip: "Change folder",
                        icon: const Icon(Icons.folder_open),
                        onPressed: _viewModel.busy
                            ? null
                            : () => _pickFolder(context),
                      ),
                    ],
                  ),
                ),
              ),
              if (_viewModel.scanning ||
                  (_viewModel.status == FetchStatus.loading &&
                      _viewModel.isEmpty))
                const SliverToBoxAdapter(
                  child: LinearProgressIndicator(),
                ),
              if (_viewModel.status == FetchStatus.success &&
                  !_viewModel.scanning &&
                  _viewModel.isEmpty)
                _messageSliver(
                  theme,
                  icon: Icons.music_off,
                  text: "No local music found in this folder.",
                  action: Button(
                    outlined: true,
                    icon: Icons.folder_open,
                    onPressed: _viewModel.busy
                        ? null
                        : () => _pickFolder(context),
                    child: const Text("Choose another folder"),
                  ),
                ),
              if (_viewModel.status == FetchStatus.failure &&
                  !_viewModel.scanning &&
                  _viewModel.isEmpty)
                _messageSliver(
                  theme,
                  icon: Icons.error_outline,
                  text: "Could not load your local music.",
                  action: Button(
                    outlined: true,
                    icon: Icons.refresh,
                    onPressed: _viewModel.load,
                    child: const Text("Retry"),
                  ),
                ),
              if (_viewModel.recentAlbums.isNotEmpty)
                ..._shelf(
                  "Recently Added",
                  _viewModel.recentAlbums,
                  height: 205,
                  top: 8,
                  (album) => AlbumGridCell(album: album),
                ),
              if (_viewModel.artists.isNotEmpty)
                ..._shelf(
                  "Artists",
                  _viewModel.artists,
                  height: 195,
                  (artist) => ArtistGridCell(artist: artist),
                ),
              if (_viewModel.songs.isNotEmpty) ...[
                _header("Songs"),
                SongListSliver(songs: _viewModel.songs),
              ],
            ],
          );
        },
      ),
    );
  }

  static Widget _header(String text, {double top = 12}) => SliverPadding(
    padding: EdgeInsets.fromLTRB(12, top, 12, 4),
    sliver: SliverToBoxAdapter(child: SectionHeader(text: text)),
  );

  /// A titled, horizontally scrolling row of grid tiles, as on the home page.
  static List<Widget> _shelf<T>(
    String title,
    List<T> items,
    Widget Function(T item) tile, {
    required double height,
    double top = 12,
  }) => [
    _header(title, top: top),
    SliverToBoxAdapter(
      child: SizedBox(
        height: height,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 10),
          itemBuilder: (context, index) =>
              SizedBox(width: 140, child: tile(items[index])),
        ),
      ),
    ),
  ];

  static Widget _messageSliver(
    ThemeData theme, {
    required IconData icon,
    required String text,
    required Widget action,
  }) => SliverFillRemaining(
    hasScrollBody: false,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Icon(icon, size: 40, color: theme.colorScheme.onSurfaceVariant),
            Text(text, textAlign: TextAlign.center),
            action,
          ],
        ),
      ),
    ),
  );

  Widget _buildSetupPrompt(BuildContext context, ThemeData theme) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  Row(
                    spacing: 10,
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        color: theme.colorScheme.primary,
                      ),
                      Text(
                        "Local Music",
                        style: theme.textTheme.titleMedium,
                      ),
                    ],
                  ),
                  Text(
                    "Choose a folder on this device to browse and play your personal music library.",
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Button(
                    icon: Icons.folder_open,
                    enabled: !_viewModel.busy,
                    onPressed: () => _pickFolder(context),
                    child: const Text("Choose folder"),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
