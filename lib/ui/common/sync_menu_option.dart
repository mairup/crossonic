/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/common/dialogs/confirmation.dart';
import 'package:crossonic/ui/common/with_context_menu.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:material_ui/material_ui.dart';

/// The confirmation a playlist asks for before its files leave the library.
/// The message belongs to the action, so both playlist surfaces ask the same
/// one question.
const String playlistRemovalConfirmation =
    "You won't be able to play this playlist offline anymore.";

/// The Sync / Synced entry: the one action every menu that can keep something
/// offline carries — song rows, album and artist rows and cover tiles, the
/// album and artist page headers, playlists, and the now-playing menu.
///
/// The label and the action are the caller's, because they are genuinely
/// different per entity: a song follows its file
/// (`SongDownloader.getStatus`), an album or an artist follows the collection
/// request (`isCollectionSynced`), a playlist follows `playlist.download`, and
/// each keeps its own path to the toggle (a collection fetches its songs
/// before the request is recorded, a playlist asks for confirmation before
/// dropping it). What every context must agree on — the label pair, the icon
/// pair, the success toast, the native-only gate — lives here, so the six
/// shapes share it instead of each writing its own copy.
///
/// Call sites gate the entry on `SongDownloader.localSyncSupported`: a browser
/// keeps no offline library, so its menus show no sync entry at all. Menus
/// never show sync progress — Settings → Local Synchronization is the only
/// status surface.
ContextMenuOption syncMenuOption(
  BuildContext context, {
  required bool synced,
  required String displayName,
  required Future<Result<void>> Function() onToggle,
  String? removalMessage,
}) {
  return ContextMenuOption(
    icon: synced
        ? Icons.download_for_offline
        : Icons.download_for_offline_outlined,
    title: synced ? "Synced" : "Sync",
    onSelected: () async {
      if (synced && removalMessage != null) {
        final confirmed = await ConfirmationDialog.showYesNo(
          context,
          message: removalMessage,
        );
        if (!(confirmed ?? false)) return;
      }
      final result = await onToggle();
      if (!context.mounted) return;
      toastResult(
        context,
        result,
        successMsg: synced ? null : "Syncing '$displayName'…",
      );
    },
  );
}
