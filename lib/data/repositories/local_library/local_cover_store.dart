/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

/// A sink for embedded cover art discovered while scanning a local library.
abstract class LocalCoverStore {
  Future<void> putCover(String coverId, List<int> bytes);

  /// Whether [coverId] has usable bytes right now: a ready cache row plus the
  /// file (or row bytes on web) behind it.
  ///
  /// A local cover has no server to re-fetch it from, and the OS may clear an
  /// app's cache directory while the rows survive — a row alone is not proof
  /// the art is still readable. The scanner re-extracts a cover that is not
  /// ready.
  Future<bool> hasReadyCover(String coverId);
}