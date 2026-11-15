/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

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

  /// Overrides [label] where the format alone would promise more than the
  /// server delivers: a lossy source comes back as mp3 at its own bit rate
  /// (the server never up-samples), so it is 'MP3', not 'MP3 320'.
  final String? labelOverride;

  const DownloadChoice({
    required this.format,
    required this.mode,
    required this.params,
    required this.extension,
    required this.sizeBytes,
    required this.sizeIsEstimate,
    this.labelOverride,
  });

  /// Shown in the chooser: 'FLAC', 'MP3 320', or the source format in upper
  /// case.
  String get label {
    final override = labelOverride;
    if (override != null) return override;
    return switch (format) {
      DownloadFormat.flac => 'FLAC',
      DownloadFormat.mp3 => 'MP3 320',
      DownloadFormat.original => extension.replaceFirst('.', '').toUpperCase(),
    };
  }
}

/// The formats worth offering for [song]. A FLAC source can be saved losslessly
/// or as the server's 320 kbps mp3 transcode, so it gets two choices. An mp3
/// source has exactly one: its own bytes, untouched. Every other source is
/// transcoded to mp3 on the fly and also saves in one press: opus, m4a and wav
/// are the formats a player may refuse, and the server clamps the transcode to
/// the source bit rate (never above 320 kbps), so nothing is up-sampled.
List<DownloadChoice> downloadChoices(Song song) {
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
  if (isMp3Source(song.contentType, song.suffix)) {
    return [
      DownloadChoice(
        format: DownloadFormat.original,
        mode: DownloadMode.plain,
        params: const {},
        extension: '.mp3',
        sizeBytes: song.size,
        sizeIsEstimate: false,
      ),
    ];
  }
  return [
    DownloadChoice(
      format: DownloadFormat.mp3,
      mode: DownloadMode.stream,
      params: const {'format': 'mp3', 'maxBitRate': '320'},
      extension: '.mp3',
      sizeBytes: _transcodeSize(song.duration, _transcodeBitRate(song)),
      sizeIsEstimate: true,
      labelOverride: 'MP3',
    ),
  ];
}

/// The bit rate the server transcodes [song] to: its own, clamped to the 320
/// kbps the server is asked for (a ceiling, the server never up-samples).
int _transcodeBitRate(Song song) {
  final bitRate = song.bitRate;
  if (bitRate == null || bitRate > 320) return 320;
  return bitRate;
}

/// An estimate of a transcode's size at [kbps]: at 320 kbps this is the 40 kB/s
/// the lossless transcode was always estimated with. The estimate is only a
/// hint next to the format name.
int? _transcodeSize(Duration? duration, [int kbps = 320]) =>
    duration == null ? null : duration.inMilliseconds * kbps * 128 ~/ 1000;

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
