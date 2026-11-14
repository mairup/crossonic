/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

enum DownloadMode { plain, stream }

/// Determines how a song should be downloaded, from its server-reported
/// metadata only. FLAC is transcoded server-side to mp3 at 320 kbps (the
/// highest the server produces on the fly); everything else is taken as the
/// original file, so sources that are already mp3 at or below 320 kbps, and
/// lossy formats like opus, are never re-encoded. A source without metadata
/// is taken as-is.
///
/// Pure function: no network, no exceptions.
({DownloadMode mode, Map<String, String> params}) determineDownloadMode(
  String? contentType,
  int? bitRate,
) {
  if (contentType?.toLowerCase() == 'audio/flac') {
    return (
      mode: DownloadMode.stream,
      params: {'format': 'mp3', 'maxBitRate': '320'},
    );
  }
  return (mode: DownloadMode.plain, params: <String, String>{});
}
