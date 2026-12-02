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
}
