/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_subtitle.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/common/dialogs/add_to_playlist.dart';
import 'package:crossonic/ui/common/dialogs/chooser.dart';
import 'package:crossonic/ui/common/dialogs/media_info.dart';
import 'package:crossonic/ui/common/download_chooser.dart';
import 'package:crossonic/ui/common/sync_menu_option.dart';
import 'package:crossonic/ui/common/toast.dart';
import 'package:crossonic/ui/common/with_context_menu.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_viewmodel.dart';
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/pointer_position.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/share_link.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sliding_up_panel/sliding_up_panel.dart';

List<ContextMenuOption> getNowPlayingMenuOptions(
  BuildContext context,
  NowPlayingViewModel viewModel, {
  PanelController? panelController,
}) => [
  ContextMenuOption(
    title: "Add to priority queue",
    onSelected: () {
      viewModel.addToQueue(true);
      Toast.show(context, "Added '${viewModel.songTitle}' to priority queue");
    },
    icon: Icons.playlist_play,
  ),
  ContextMenuOption(
    title: "Add to queue",
    onSelected: () {
      viewModel.addToQueue(false);
      Toast.show(context, "Added '${viewModel.songTitle}' to queue");
    },
    icon: Icons.playlist_add,
  ),
  ContextMenuOption(
    title: viewModel.favorite ? "Remove from favorites" : "Add to favorites",
    onSelected: () {
      viewModel.toggleFavorite();
    },
    icon: viewModel.favorite ? Icons.heart_broken : Icons.favorite,
  ),
  // the same relative position as in a song row: the library action sits with
  // the collection-level actions, before the entries that are not about it
  if (viewModel.song != null &&
      viewModel.syncSupported &&
      !isLocalLibraryId(viewModel.song!.id))
    syncMenuOption(
      context,
      synced: viewModel.synced,
      displayName: viewModel.songTitle,
      onToggle: viewModel.toggleSync,
    ),
  ContextMenuOption(
    title: "Add to playlist",
    onSelected: () {
      if (viewModel.song == null) return;
      if (panelController?.isAttached ?? false) {
        panelController?.close();
      }
      AddToPlaylistDialog.show(
        context,
        viewModel.songTitle,
        () async => Result.ok([viewModel.song!]),
      );
    },
    icon: Icons.playlist_add,
  ),
  if (viewModel.song != null && !isLocalLibraryId(viewModel.song!.id))
    ContextMenuOption(
      title: "Download",
      icon: Icons.download,
      onSelected: () => _saveToDisk(context, viewModel),
    ),
  if (viewModel.song != null && !isLocalLibraryId(viewModel.song!.id))
    ContextMenuOption(
      title: "Share",
      icon: Icons.share,
      onSelected: () => shareItem(context, songShareLink(viewModel.song!.id)),
    ),
  if (viewModel.album != null)
    ContextMenuOption(
      title: "Go to release",
      onSelected: () {
        if (panelController?.isAttached ?? false) {
          panelController?.close();
        }
        context.router.push(AlbumRoute(albumId: viewModel.album!.id));
      },
      icon: Icons.album,
    ),
  if (viewModel.artists.isNotEmpty)
    ContextMenuOption(
      title: "Go to artist",
      onSelected: () async {
        final artistId = await ChooserDialog.chooseArtist(
          context,
          viewModel.artists.toList(),
        );
        if (!context.mounted || artistId == null) return;
        if (panelController?.isAttached ?? false) {
          panelController?.close();
        }
        context.router.push(ArtistRoute(artistId: artistId));
      },
      icon: Icons.person,
    ),
  ContextMenuOption(
    title: "Info",
    icon: Icons.info_outline,
    onSelected: () {
      MediaInfoDialog.showSong(context, viewModel.song!.id);
    },
  ),
];

/// Saves the current song as one file, exactly the way a song row does: a song
/// with more than one format on offer (a FLAC source) opens the format chooser,
/// everything else saves in one press — with the same card showing the transfer
/// until the file is saved.
Future<void> _saveToDisk(
  BuildContext context,
  NowPlayingViewModel viewModel,
) async {
  final song = viewModel.song;
  if (song == null) return;
  final choices = downloadChoices(song);
  Future<Result<String>> transfer(
    DownloadChoice choice, {
    DownloadProgress? onProgress,
    DownloadCancellation? cancellation,
  }) => viewModel.saveChoice(
    choice,
    onProgress: onProgress,
    cancellation: cancellation,
  );
  final saved = choices.length == 1
      ? await DownloadChooser.showSaving(
          context,
          title: song.title,
          subtitle: downloadSubtitle(song),
          choices: choices,
          cursor: PointerPositionTracker.last,
          transfer: transfer,
        )
      : await DownloadChooser.show(
          context,
          title: song.title,
          subtitle: downloadSubtitle(song),
          choices: choices,
          cursor: PointerPositionTracker.last,
          transfer: transfer,
        );
  if (saved != null && context.mounted) {
    Toast.show(context, "Saved ${saved.label}");
  }
}
