/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_choices.dart';
import 'package:crossonic/data/repositories/playlist/download_format.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';

// The file name a saved download is offered under, for a browser's download
// attribute and for file systems that have to accept it: tags carry any
// character, including path separators and characters Windows rejects.

/// Characters a file name cannot carry on every target file system.
const _forbidden = r'/\:*?"<>|';

/// Longest base name kept, so a long tag cannot produce an unusable file name.
const _maxBaseLength = 120;

/// The extension the saved file actually has: a transcoded download is always
/// served as mp3, otherwise the extension follows the served content type.
String extensionFor(String? contentType, DownloadMode mode) {
  if (mode == DownloadMode.stream) return ".mp3";
  // content types may carry parameters ('audio/mpeg; charset=...')
  switch (normalizedContentType(contentType)) {
    case "audio/mpeg":
      return ".mp3";
    case "audio/opus":
      return ".opus";
    case "audio/ogg":
      return ".ogg";
    case "audio/aac" || "audio/mp4":
      return ".m4a";
    case "audio/flac":
      return ".flac";
    default:
      return ".audio";
  }
}

/// The file name a download is saved under: `<artist> - <title>` plus the
/// extension of the file the server actually serves.
String downloadFilename(Song song, DownloadMode mode) {
  return "${_baseName(song)}${extensionFor(song.contentType, mode)}";
}

/// The file name for [song] in [choice]'s format, using the extension the
/// served bytes actually have.
String downloadFilenameForChoice(Song song, DownloadChoice choice) =>
    "${_baseName(song)}${choice.extension}";

/// The sanitized `<artist> - <title>` (or id fallback) without an extension.
String _baseName(Song song) {
  final title = _sanitize(song.title);
  final artist = _sanitize(song.displayArtist);
  // a track with no usable title is named by its id: an empty name would
  // leave the browser with nothing to save the file as
  var base = title.isEmpty
      ? _sanitize(song.id)
      : (artist.isEmpty ? title : "$artist - $title");
  if (base.isEmpty) base = "download";
  if (base.length > _maxBaseLength) {
    base = base.substring(0, _maxBaseLength).trimRight();
  }
  return base;
}

/// Drops the characters no file system wants and the control characters that
/// would break the download attribute, then collapses whitespace runs so the
/// name stays one readable line. Unicode is kept: the library has non-ASCII
/// tags.
String _sanitize(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    if (rune < 0x20 || rune == 0x7f) continue;
    final char = String.fromCharCode(rune);
    if (_forbidden.contains(char)) continue;
    buffer.write(char);
  }
  return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}
