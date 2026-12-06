/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/utils/result.dart';

abstract interface class HomeComponentDataSource<T> {
  Future<Result<Iterable<T>>> get(int count, {String? seed});
}

/// The error for a merged section read that returned no items and at least
/// one failure — every source failed, the offline-with-nothing case: the
/// first source's error, wrapped when a source threw something that is not
/// an [Exception] ([Result.error] only carries Exceptions).
Exception allSourcesFailed(List<SourceFailure> failures) {
  final error = failures.first.error;
  return error is Exception ? error : Exception("home source failed: $error");
}
