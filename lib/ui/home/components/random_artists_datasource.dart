/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math';

import 'package:collection/collection.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/ui/home/components/data_source.dart';
import 'package:crossonic/utils/result.dart';

/// The random artists section as ONE merged read over the local source and
/// every authenticated server, shuffled with the home's seed so the section
/// is stable for a given seed. A failed source is skipped; only when every
/// source failed does the section show its failure state.
class RandomArtistsDataSource implements HomeComponentDataSource<Artist> {
  final MultiSourceLibrary _library;

  RandomArtistsDataSource({required this._library});

  @override
  Future<Result<Iterable<Artist>>> get(int count, {String? seed}) async {
    final result = await _library.artists();
    if (result.items.isEmpty && result.failures.isNotEmpty) {
      return Result.error(allSourcesFailed(result.failures));
    }
    return Result.ok(
      result.items
          .shuffled(seed != null ? Random(seed.hashCode) : null)
          .take(count),
    );
  }
}
