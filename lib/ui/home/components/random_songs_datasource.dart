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

/// The random songs section as ONE merged read over the local source and
/// every authenticated server, drawn with the home's single seed so the
/// section is stable for a given seed. A failed source is skipped; only when
/// every source failed does the section show its failure state.
class RandomSongsDataSource implements HomeComponentDataSource<Song> {
  final MultiSourceLibrary _library;

  RandomSongsDataSource({required this._library});

  @override
  Future<Result<Iterable<Song>>> get(int count, {String? seed}) async {
    final result = await _library.randomSongs(count: count, seed: seed);
    if (result.items.isEmpty && result.failures.isNotEmpty) {
      return Result.error(allSourcesFailed(result.failures));
    }
    return Result.ok(result.items);
  }
}
