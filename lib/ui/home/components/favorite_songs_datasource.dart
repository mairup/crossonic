/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/home/components/data_source.dart';
import 'package:crossonic/utils/result.dart';

/// The favorite songs section as ONE merged read over the local source and
/// every authenticated server: a song appears when any source stars it, and
/// a source that fails is skipped. Only when every source failed (no items
/// and at least one failure) does the section show its failure state.
class FavoriteSongsDataSource implements HomeComponentDataSource<Song> {
  final MultiSourceLibrary _library;

  FavoriteSongsDataSource({required this._library});

  @override
  Future<Result<Iterable<Song>>> get(int count, {String? seed}) async {
    final result = await _library.starredSongs();
    if (result.items.isEmpty && result.failures.isNotEmpty) {
      return Result.error(allSourcesFailed(result.failures));
    }
    return Result.ok(result.items.take(count));
  }
}
