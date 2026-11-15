/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

enum DownloadMode { plain, stream }

/// The MIME type without parameters, trimmed and lower case: servers spell the
/// same type with and without a charset parameter and as `x-flac`.
String? normalizedContentType(String? contentType) =>
    contentType?.split(';').first.trim().toLowerCase();

/// Whether the source file is FLAC, from the content type or the file suffix.
bool isFlacSource(String? contentType, String? suffix) {
  final type = normalizedContentType(contentType);
  if (type == "audio/flac" || type == "audio/x-flac") return true;
  return suffix?.trim().toLowerCase() == "flac";
}

/// Whether the source file is mp3, from the content type or the file suffix:
/// mp3 is the only source saved as its untouched original bytes.
bool isMp3Source(String? contentType, String? suffix) {
  final type = normalizedContentType(contentType);
  if (type == "audio/mpeg" ||
      type == "audio/mp3" ||
      type == "audio/x-mpeg" ||
      type == "audio/mpeg3") {
    return true;
  }
  return suffix?.trim().toLowerCase() == "mp3";
}

/// Determines how a song should be downloaded, from its server-reported
/// metadata only. mp3 is taken as the original file. Every other source is
/// transcoded server-side to mp3 at 320 kbps (the highest the server produces
/// on the fly): a FLAC download as mp3 is what the small format is for, and
/// opus, m4a, wav and unknown formats are exactly the files a player may
/// refuse to open. A source without metadata is transcoded too, because a file
/// of unknown format is worse than a transcode.
///
/// Pure function: no network, no exceptions.
({DownloadMode mode, Map<String, String> params}) determineDownloadMode(
  String? contentType,
  int? bitRate, {
  String? suffix,
}) {
  if (isMp3Source(contentType, suffix)) {
    return (mode: DownloadMode.plain, params: <String, String>{});
  }
  return (
    mode: DownloadMode.stream,
    params: {'format': 'mp3', 'maxBitRate': '320'},
  );
}
