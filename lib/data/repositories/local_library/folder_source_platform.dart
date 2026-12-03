/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

/// The seam the sync folder picker is injected through: returns the picked
/// folder (a plain path, a SAF tree URI or a bookmark URI), or null when the
/// user cancelled.
typedef FolderPicker = Future<String?> Function({String? initialFolder});

/// Whether [folder] can be handed to a desktop folder chooser as an initial
/// directory.
///
/// The rule is deliberately only "a non-empty string that is not a provider
/// URI": `~/Music` is still usable as a string even though it is not absolute,
/// because expanding it is the file chooser's/platform's business; what must
/// never reach it is a SAF tree URI or an iOS bookmark URI, which are not
/// filesystem paths at all.
bool isPlainFolderPath(String? folder) {
  if (folder == null) return false;
  final value = folder.trim();
  if (value.isEmpty) return false;
  return !value.startsWith('content://') && !value.startsWith('urlbookmark://');
}

/// The desktop picker: a native folder chooser through file_selector. It
/// returns a plain filesystem path — no SAF tree, no bookmark — which is what
/// FileSystemTreeSource and FileSystemSyncFolder consume.
Future<String?> pickFolderWithFileSelector({String? initialFolder}) {
  return getDirectoryPath(
    initialDirectory: isPlainFolderPath(initialFolder) ? initialFolder : null,
    confirmButtonText: 'Choose folder',
  );
}

/// Resolves the folder picker for [platform] (defaults to
/// defaultTargetPlatform): null on the web (there is no local library there),
/// the SAF tree picker on Android, the persisted-URI bookmark picker on iOS,
/// and [desktopPicker] (file_selector by default) on Linux/macOS/Windows.
FolderPicker defaultFolderPicker({
  TargetPlatform? platform,
  SyncFolderSafClient? saf,
  FolderPicker? desktopPicker,
}) {
  if (kIsWeb) {
    return ({String? initialFolder}) async => null;
  }
  switch (platform ?? defaultTargetPlatform) {
    case TargetPlatform.android:
      final client = saf ?? MethodChannelSyncFolderSaf();
      return ({String? initialFolder}) =>
          client.pickDirectory(initialUri: initialFolder);
    case TargetPlatform.iOS:
      return ({String? initialFolder}) async {
        final picked = await FileDownloader().uri.pickDirectory(
          persistedUriPermission: true,
        );
        // The bookmark URI is what the caller stores; SongDownloader runs its
        // own activation and validation on every use of the setting.
        return picked?.toString();
      };
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      return desktopPicker ?? pickFolderWithFileSelector;
    default:
      return desktopPicker ?? pickFolderWithFileSelector;
  }
}
