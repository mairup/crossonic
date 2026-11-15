/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';

enum DownloadFormat { flac, mp3, original }

/// One format the user can save a song as. [mode] and [params] are exactly what
/// [SongDownloader.downloadUriFor] needs; [extension] is the extension the
/// served bytes actually have; [sizeBytes] is the exact original size when
/// known and an estimate for a transcode (flagged by [sizeIsEstimate]).
class DownloadChoice {
  final DownloadFormat format;
  final DownloadMode mode;
  final Map<String, String> params;
  final String extension;
  final int? sizeBytes;
  final bool sizeIsEstimate;
  const DownloadChoice({
    required this.format,
    required this.mode,
    required this.params,
    required this.extension,
    required this.sizeBytes,
    required this.sizeIsEstimate,
  });

  /// Shown in the chooser: 'FLAC', 'MP3 320', or the source format in upper
  /// case.
  String get label => switch (format) {
    DownloadFormat.flac => 'FLAC',
    DownloadFormat.mp3 => 'MP3 320',
    DownloadFormat.original => extension.replaceFirst('.', '').toUpperCase(),
  };
}

/// The formats worth offering for [song]. A FLAC source can be saved losslessly
/// or as the server's 320 kbps mp3 transcode, so it gets two choices. Every
/// other source has exactly one: its own bytes, untouched (re-encoding an
/// already lossy file would only lose quality), so the UI skips the chooser.
List<DownloadChoice> downloadChoices(Song song) {
  final extension = extensionFor(song.contentType, DownloadMode.plain);
  if (isFlacSource(song.contentType, song.suffix)) {
    return [
      DownloadChoice(
        format: DownloadFormat.flac,
        mode: DownloadMode.plain,
        params: const {},
        extension: '.flac',
        sizeBytes: song.size,
        sizeIsEstimate: false,
      ),
      DownloadChoice(
        format: DownloadFormat.mp3,
        mode: DownloadMode.stream,
        params: const {'format': 'mp3', 'maxBitRate': '320'},
        extension: '.mp3',
        sizeBytes: _transcodeSize(song.duration),
        sizeIsEstimate: true,
      ),
    ];
  }
  return [
    DownloadChoice(
      format: DownloadFormat.original,
      mode: DownloadMode.plain,
      params: const {},
      extension: extension,
      sizeBytes: song.size,
      sizeIsEstimate: false,
    ),
  ];
}

/// 320 kbps is 40 kB/s; the estimate is only a hint next to the format name.
int? _transcodeSize(Duration? duration) =>
    duration == null ? null : duration.inMilliseconds * 40960 ~/ 1000;

/// The choice that keeps the previous single-click behaviour: the last entry
/// (the FLAC source's mp3 transcode, or the only choice for anything else).
DownloadChoice defaultDownloadChoice(Song song) => downloadChoices(song).last;

/// '3.4 MB' / '≈1.1 MB', or null when nothing is known.
String? downloadSizeHint(DownloadChoice choice) {
  final bytes = choice.sizeBytes;
  if (bytes == null || bytes <= 0) return null;
  final mb = bytes / (1024 * 1024);
  final text = mb >= 1
      ? '${mb.toStringAsFixed(1)} MB'
      : '${(bytes / 1024).round()} kB';
  return choice.sizeIsEstimate ? '≈$text' : text;
}
