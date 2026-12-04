/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';

/// Wires the picked sync folder to the local library source.
///
/// The sync folder IS the local library folder (see LocalLibrarySource), so a
/// folder the user picks in the settings must reach the library and index
/// itself: on every folder change reported by [downloader], update the
/// library's folder, refresh its path cache, and scan the new folder. The
/// first notification (the folder resolved at startup) is skipped: [onScan]
/// runs only after a change the user made, and runs after the scan finishes.
void wireLocalLibraryToSyncFolder({
  required SongDownloader downloader,
  required LocalLibrarySource library,
  void Function()? onScan,
}) {
  downloader.onLayoutChanged = library.refresh;
  var lastFolder = downloader.syncFolder;
  downloader.addListener(() {
    final folder = downloader.syncFolder;
    if (folder == lastFolder) return;
    lastFolder = folder;
    library.folder = folder;
    unawaited(() async {
      try {
        if (folder == null || folder.isEmpty) {
          await library.clear();
        } else {
          await library.refresh();
          await library.scan();
        }
        onScan?.call();
      } catch (e, st) {
        Log.error(
          "Failed to update local library after sync folder change",
          e: e,
          st: st,
        );
      }
    }());
  });
}
