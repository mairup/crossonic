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
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/common/clickable_list_item_with_context_menu.dart';
import 'package:crossonic/ui/common/cover_art.dart';
import 'package:crossonic/ui/common/dialogs/add_to_playlist.dart';
import 'package:crossonic/ui/common/dialogs/chooser.dart';
import 'package:crossonic/ui/common/dialogs/media_info.dart';
import 'package:crossonic/ui/common/download_chooser.dart';
import 'package:crossonic/ui/common/song_list_item_viewmodel.dart';
import 'package:crossonic/ui/common/song_playing_indicator.dart';
import 'package:crossonic/ui/common/toast.dart';
import 'package:crossonic/ui/common/with_context_menu.dart';
import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/format.dart';
import 'package:crossonic/utils/pointer_position.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:crossonic/utils/share_link.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class SongListItem extends StatefulWidget {
  final Song song;

  final bool showArtist;
  final bool showAlbum;
  final bool showYear;
  final bool showBpm;
  final bool showTrackNr;
  final int fallbackTrackNr;
  final int trackDigits;
  final bool showDuration;
  final int? reorderIndex;

  final bool showPlaybackStatus;
  final bool editMode;
  final bool enableLongPressReorder;
  final bool showDragHandle;
  final bool showRemoveButton;
  final DownloadStatus downloadStatus;
  final bool opaque;

  /// Whether this platform saves downloads as single files instead of keeping
  /// an offline library. Injectable so both branches are testable off web.
  final bool webDownload;

  final void Function(bool ctrlPressed)? onTap;
  final bool disableGoToAlbum;
  final bool disableGoToArtist;

  final void Function()? onRemove;

  const SongListItem({
    super.key,
    required this.song,
    this.showArtist = true,
    this.showAlbum = false,
    this.showYear = true,
    this.showBpm = false,
    this.showTrackNr = false,
    this.fallbackTrackNr = 0,
    this.trackDigits = 2,
    this.showDuration = true,
    this.showPlaybackStatus = true,
    this.editMode = false,
    this.enableLongPressReorder = false,
    this.showDragHandle = false,
    this.showRemoveButton = false,
    this.downloadStatus = DownloadStatus.none,
    this.disableGoToAlbum = false,
    this.disableGoToArtist = false,
    this.onTap,
    this.onRemove,
    this.reorderIndex,
    this.opaque = false,
    this.webDownload = kIsWeb,
  });

  @override
  State<SongListItem> createState() => _SongListItemState();
}

class _SongListItemState extends State<SongListItem> {
  late final SongListItemViewModel viewModel;

  @override
  void initState() {
    super.initState();
    viewModel = SongListItemViewModel(
      favoritesRepository: context.read(),
      playbackManager: context.read(),
      song: widget.song,
      downloader: context.read<SongDownloader>(),
      // web saves one file to the browser's downloads and keeps no library, so
      // there is no download state to show
      trackDownloadStatus: !widget.webDownload,
      disablePlaybackStatus: !widget.showPlaybackStatus,
    );
    viewModel.addListener(_onViewModelChanged);
  }

  void _onViewModelChanged() {
    if (viewModel.consumeDownloadFailure() && mounted) {
      Toast.show(context, "Download of '${widget.song.title}' failed");
    }
  }

  @override
  void dispose() {
    viewModel.removeListener(_onViewModelChanged);
    viewModel.dispose();
    super.dispose();
  }

  Future<void> _save(BuildContext context) async {
    final choices = downloadChoices(widget.song);
    final box = context.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    // one card for both saves: it asks for a format when there is a choice to
    // make, and opens straight into the transfer when there is not, so the
    // bytes arriving (including a server-side transcode) are visible before the
    // platform save dialog can show up
    Future<Result<String>> transfer(
      DownloadChoice choice, {
      DownloadProgress? onProgress,
      DownloadCancellation? cancellation,
    }) => viewModel.saveChoice(
      choice,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    // the press that picked the menu item is what the popup follows; the row
    // rect stays as the fallback for a press that was never recorded
    final cursor = PointerPositionTracker.last;
    final saved = choices.length == 1
        ? await DownloadChooser.showSaving(
            context,
            title: widget.song.title,
            subtitle: downloadSubtitle(widget.song),
            choices: choices,
            anchor: anchor,
            cursor: cursor,
            transfer: transfer,
          )
        : await DownloadChooser.show(
            context,
            title: widget.song.title,
            subtitle: downloadSubtitle(widget.song),
            choices: choices,
            anchor: anchor,
            cursor: cursor,
            transfer: transfer,
          );
    if (saved != null && context.mounted) {
      Toast.show(context, "Saved ${saved.label}");
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, snapshot) {
        final s = widget.song;
        String year = "Unknown year";
        if (s.originalDate != null) {
          year = s.originalDate!.year.toString();
        }
        if (s.releaseDate != null &&
            s.releaseDate?.year != s.originalDate?.year) {
          year += "/${s.releaseDate!.year}";
        }
        final reorderable =
            widget.enableLongPressReorder && widget.reorderIndex != null;
        // playlist downloads report their status from the parent widget;
        // single-track downloads track it in the view model
        final dlStatus = widget.downloadStatus != DownloadStatus.none
            ? widget.downloadStatus
            : viewModel.downloadStatus;
        // a phone's save dialog hands the file to the system file manager, so
        // an offline library copy beside it is the same download twice: the row
        // carries one Download there. Desktop keeps the offline toggle, which
        // is the only library copy those builds have.
        final singleDownload =
            !widget.webDownload &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS);
        final item = ClickableListItemWithContextMenu(
          title: widget.song.title,
          titleBold: viewModel.playbackStatus != null,
          opaque: widget.opaque,
          contextMenuOnLongPress: !widget.enableLongPressReorder,
          extraInfo: [
            if (widget.showArtist) s.displayArtist,
            if (widget.showAlbum) s.album?.name ?? "Unknown album",
            if (widget.showYear) year,
            if (widget.showBpm) s.bpm != null ? "${s.bpm} BPM" : "Unknown bpm",
          ],
          leading: SongLeadingWidget(
            viewModel: viewModel,
            coverId: s.coverId,
            trackNr: widget.showTrackNr
                ? s.trackNr ?? widget.fallbackTrackNr
                : null,
            trackDigits: widget.trackDigits,
            reorderIndex: widget.reorderIndex,
            showDragHandle: widget.showDragHandle,
          ),
          trailingInfo: widget.showDuration
              ? (s.duration != null ? formatDuration(s.duration!) : "??:??")
              : null,
          onTap: widget.onTap != null
              ? () {
                  if (!widget.editMode) {
                    widget.onTap!(HardwareKeyboard.instance.isControlPressed);
                  }
                }
              : null,
          isFavorite: viewModel.favorite,
          downloadStatus: dlStatus,
          options: widget.editMode
              ? const []
              : [
                  ContextMenuOption(
                    icon: Icons.play_arrow,
                    title: "Play",
                    onSelected: () {
                      viewModel.playSong();
                    },
                  ),
                  ContextMenuOption(
                    icon: Icons.playlist_play,
                    title: "Add to priority queue",
                    onSelected: () {
                      viewModel.addToQueue(true);
                      Toast.show(
                        context,
                        "Added '${s.title}' to priority queue",
                      );
                    },
                  ),
                  ContextMenuOption(
                    icon: Icons.playlist_add,
                    title: "Add to queue",
                    onSelected: () {
                      viewModel.addToQueue(false);
                      Toast.show(context, "Added '${s.title}' to queue");
                    },
                  ),
                  ContextMenuOption(
                    icon: viewModel.favorite
                        ? Icons.heart_broken
                        : Icons.favorite,
                    title: viewModel.favorite
                        ? "Remove from favorites"
                        : "Add to favorites",
                    onSelected: () async {
                      final result = await viewModel.toggleFavorite();
                      if (!context.mounted) return;
                      toastResult(context, result);
                    },
                  ),
                  ContextMenuOption(
                    icon: Icons.playlist_add,
                    title: "Add to playlist",
                    onSelected: () {
                      AddToPlaylistDialog.show(
                        context,
                        s.title,
                        () async => Result.ok([s]),
                      );
                    },
                  ),
                  if (widget.webDownload || singleDownload)
                    ContextMenuOption(
                      icon: Icons.download,
                      title: "Download",
                      onSelected: () => _save(context),
                    )
                  else
                    ContextMenuOption(
                      icon: dlStatus == DownloadStatus.downloaded
                          ? Icons.file_download_off
                          : Icons.download,
                      title: dlStatus == DownloadStatus.downloaded
                          ? "Remove download"
                          : "Download",
                      onSelected: () async {
                        final result = await viewModel.toggleDownload();
                        if (!context.mounted) return;
                        toastResult(context, result);
                      },
                    ),
                  if (!widget.webDownload && !singleDownload)
                    // the save-to-disk path beside the offline toggle: the
                    // platform's save dialog picks the location, and a closed
                    // dialog reports CanceledException, which toastResult
                    // keeps silent
                    ContextMenuOption(
                      icon: Icons.save_alt,
                      title: "Save to Downloads…",
                      onSelected: () => _save(context),
                    ),
                  ContextMenuOption(
                    icon: Icons.share,
                    title: "Share",
                    onSelected: () => shareItem(context, songShareLink(s.id)),
                  ),
                  if (!widget.disableGoToAlbum && s.album != null)
                    ContextMenuOption(
                      icon: Icons.album,
                      title: "Go to release",
                      onSelected: () {
                        context.router.push(AlbumRoute(albumId: s.album!.id));
                      },
                    ),
                  if (!widget.disableGoToArtist && s.artists.isNotEmpty)
                    ContextMenuOption(
                      icon: Icons.person,
                      title: "Go to artist",
                      onSelected: () async {
                        final router = context.router;
                        final artistId = await ChooserDialog.chooseArtist(
                          context,
                          s.artists.toList(),
                        );
                        if (artistId == null) return;
                        router.push(ArtistRoute(artistId: artistId));
                      },
                    ),
                  ContextMenuOption(
                    title: "Info",
                    icon: Icons.info_outline,
                    onSelected: () {
                      MediaInfoDialog.showSong(context, s.id);
                    },
                  ),
                  if (widget.onRemove != null && !widget.showRemoveButton)
                    ContextMenuOption(
                      icon: Icons.playlist_remove,
                      title: "Remove",
                      onSelected: widget.onRemove,
                    ),
                ],
          extraTrailing: [
            if (widget.onRemove != null && widget.showRemoveButton)
              IconButton(
                onPressed: widget.onRemove,
                icon: const Icon(Icons.delete_outline),
              ),
          ],
        );
        if (!reorderable) return item;
        return ReorderableDelayedDragStartListener(
          index: widget.reorderIndex!,
          child: item,
        );
      },
    );
  }
}

class SongLeadingWidget extends StatelessWidget {
  final int? trackNr;
  final int? trackDigits;
  final String? coverId;
  final int? reorderIndex;
  final bool showDragHandle;

  final SongListItemViewModel viewModel;

  const SongLeadingWidget({
    super.key,
    this.trackNr,
    this.trackDigits,
    this.coverId,
    this.reorderIndex,
    this.showDragHandle = false,
    required this.viewModel,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    Widget leading;
    if (trackNr != null) {
      leading = SizedBox.square(
        dimension: 40,
        child: Center(
          child: viewModel.playbackStatus == null
              ? Text(
                  trackNr!.toString().padLeft(trackDigits ?? 2, "0"),
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodyMedium!.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                )
              : SongPlayingIndicator(
                  playbackStatus: viewModel.playbackStatus!,
                  onPlay: viewModel.play,
                  onPause: viewModel.pause,
                ),
        ),
      );
    } else {
      if (viewModel.playbackStatus == null) {
        leading = CoverArt(
          placeholderIcon: Icons.album,
          coverId: coverId,
          borderRadius: BorderRadius.circular(5),
          size: 40,
        );
      } else {
        leading = SizedBox.square(
          dimension: 40,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: Stack(
              fit: StackFit.expand,
              children: [
                CoverArt(
                  placeholderIcon: Icons.album,
                  coverId: coverId,
                  size: 40,
                ),
                if (viewModel.playbackStatus != null)
                  const ColoredBox(color: Color.fromARGB(90, 0, 0, 0)),
                if (viewModel.playbackStatus != null)
                  SongPlayingIndicator(
                    playbackStatus: viewModel.playbackStatus!,
                    onPlay: viewModel.play,
                    onPause: viewModel.pause,
                    color: Colors.white,
                  ),
              ],
            ),
          ),
        );
      }
    }
    leading = Padding(padding: const EdgeInsets.only(left: 4), child: leading);
    if (reorderIndex != null && showDragHandle) {
      leading = ReorderableDragStartListener(
        index: reorderIndex!,
        child: Material(
          color: Colors.transparent,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(Icons.drag_handle),
              ),
              leading,
            ],
          ),
        ),
      );
    }
    return leading;
  }
}
