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

/// Windows reserved DOS device names (with or without an extension).
final _windowsReservedFlatName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
  caseSensitive: false,
);

/// A flat name Windows reserves as a DOS device, with or without an extension.
/// The sync layout reads the same rule, so a name the download refuses is
/// never used as a folder component either.
bool isWindowsReservedName(String name) =>
    _windowsReservedFlatName.hasMatch(name);

/// Longest base name kept, so a long tag cannot produce an unusable file name.
const _maxBaseLength = 120;

/// Encodes [songId] into a deterministic, reversible, filesystem- and SAF-safe
/// flat file name.
///
/// Scoped song ids (`serverId:rawId`) contain `:`, which Windows NTFS rejects
/// and Android SAF silently rewrites to `_`. Percent-encoding `%`, forbidden
/// filesystem characters, control bytes, `.`/`..`, trailing dots/spaces, and
/// Windows reserved device names keeps every target filesystem consistent
/// while leaving legacy unscoped ids (e.g. `song1`) unchanged.
String safeFlatFilename(String songId) {
  if (songId.isEmpty) return '';
  final buffer = StringBuffer();
  final units = songId.codeUnits;
  final isDotOnly = songId == '.' || songId == '..';
  final isReserved = isWindowsReservedName(songId);
  for (var i = 0; i < units.length; i++) {
    final code = units[i];
    final isLast = i == units.length - 1;
    final escape =
        code == 0x25 || // %
        code < 0x20 ||
        code == 0x7F ||
        (code < 0x80 && _forbidden.contains(String.fromCharCode(code))) ||
        (isDotOnly && code == 0x2E) ||
        (isLast && (code == 0x2E || code == 0x20)) ||
        (isReserved && i == 0);
    if (escape) {
      buffer.write('%');
      buffer.write(code.toRadixString(16).toUpperCase().padLeft(2, '0'));
    } else {
      buffer.writeCharCode(code);
    }
  }
  return buffer.toString();
}

/// Reverses [safeFlatFilename], decoding percent-encoded ASCII escapes while
/// leaving unencoded legacy names (and arbitrary user filenames with stray
/// `%`) intact.
String songIdFromFlatFilename(String name) {
  if (!name.contains('%')) return name;
  final buffer = StringBuffer();
  for (var i = 0; i < name.length; i++) {
    if (name.codeUnitAt(i) == 0x25 && i + 2 < name.length) {
      final hi = _hexValue(name.codeUnitAt(i + 1));
      final lo = _hexValue(name.codeUnitAt(i + 2));
      if (hi >= 0 && lo >= 0) {
        final value = (hi << 4) | lo;
        if (value < 0x80) {
          buffer.writeCharCode(value);
          i += 2;
          continue;
        }
      }
    }
    buffer.writeCharCode(name.codeUnitAt(i));
  }
  return buffer.toString();
}

int _hexValue(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
  if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
  if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
  return -1;
}

/// The extension the saved file actually has: a transcoded download is always
/// served as mp3, otherwise the extension follows the served content type.
String extensionFor(String? contentType, DownloadMode mode, {String? suffix}) {
  if (mode == DownloadMode.stream) return ".mp3";
  // the chooser and the extension use the same predicates, so the x-* aliases
  // and the file suffix are handled in one place
  if (isMp3Source(contentType, suffix)) return ".mp3";
  if (isFlacSource(contentType, suffix)) return ".flac";
  // content types may carry parameters ('audio/mpeg; charset=...')
  switch (normalizedContentType(contentType)) {
    case "audio/opus":
      return ".opus";
    case "audio/ogg":
      return ".ogg";
    case "audio/aac" || "audio/mp4":
      return ".m4a";
    default:
      return ".audio";
  }
}

/// The file name a download is saved under: `<artist> - <title>` plus the
/// extension of the file the server actually serves.
String downloadFilename(Song song, DownloadMode mode) {
  return "${_baseName(song)}${extensionFor(song.contentType, mode, suffix: song.suffix)}";
}

/// The file name for [song] in [choice]'s format, using the extension the
/// served bytes actually have.
String downloadFilenameForChoice(Song song, DownloadChoice choice) =>
    "${_baseName(song)}${choice.extension}";

/// The sanitized `<artist> - <title>` (or id fallback) without an extension.
String _baseName(Song song) {
  final title = sanitizeFileName(song.title);
  final artist = sanitizeFileName(song.displayArtist);
  // a track with no usable title is named by its id: an empty name would
  // leave the browser with nothing to save the file as
  var base = title.isEmpty
      ? sanitizeFileName(song.id)
      : (artist.isEmpty ? title : "$artist - $title");
  if (base.isEmpty) base = "download";
  if (base.length > _maxBaseLength) {
    var cut = base.substring(0, _maxBaseLength);
    // the cut can land inside an emoji pair, leaving a lone high surrogate
    final last = cut.codeUnitAt(cut.length - 1);
    if (last >= 0xD800 && last <= 0xDBFF) {
      cut = cut.substring(0, cut.length - 1);
    }
    base = cut.trimRight();
  }
  return base;
}

/// Drops the characters no file system wants and the control characters that
/// would break the download attribute, then collapses whitespace runs so the
/// name stays one readable line. Unicode is kept: the library has non-ASCII
/// tags.
///
/// Shared with the sync layout: a path component is sanitized by the same
/// rule, so a saved download and its library file always agree on the name.
String sanitizeFileName(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    if (rune < 0x20 || rune == 0x7f) continue;
    final char = String.fromCharCode(rune);
    if (_forbidden.contains(char)) continue;
    buffer.write(char);
  }
  return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}
