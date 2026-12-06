/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/home/components/data_source.dart';
import 'package:crossonic/utils/result.dart';

/// The releases section as ONE merged read over the local source and every
/// authenticated server, for the section's [AlbumsSortMode]. A failed source
/// is skipped; only when every source failed does the section show its
/// failure state.
class ReleasesDataSource implements HomeComponentDataSource<Album> {
  final MultiSourceLibrary _library;
  final AlbumsSortMode _mode;

  ReleasesDataSource({required this._mode, required this._library});

  @override
  Future<Result<Iterable<Album>>> get(int count, {String? seed}) async {
    final result = await _library.albums(
      type: albumListTypeFor(_mode),
      // only the random mode draws with the home's seed; the other modes
      // have a stable order of their own
      seed: _mode == AlbumsSortMode.random ? seed : null,
      size: count,
    );
    if (result.items.isEmpty && result.failures.isNotEmpty) {
      return Result.error(allSourcesFailed(result.failures));
    }
    return Result.ok(result.items);
  }
}
