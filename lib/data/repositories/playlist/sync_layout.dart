/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';

/// The human-first layout a song has inside the offline sync folder.
///
/// The path is built from the tuple (album artist, album, disc, track), which
/// is unique per server: two different songs cannot produce the same path by
/// construction, so the layout never needs collision handling.
///
/// Pure functions only: no IO, no database, no Flutter imports.

/// File suffixes the server may report that are kept verbatim.
const _knownSuffixes = {'mp3', 'flac', 'ogg', 'opus', 'm4a'};

/// One path component, sanitized by the same rule a saved download uses
/// ([sanitizeFileName]), so both surfaces agree on the name.
///
/// Returns an empty string when the value names nothing a folder can be built
/// from: an empty name, `.` or `..` (a dot-dot component moves the path out
/// of the album directory, and out of the sync folder at the root), or a
/// reserved DOS device name, which Windows refuses to create. The layout
/// builders already replace an empty component with a fallback, so the
/// guarantee lives in one place.
String sanitizeSyncComponent(String value) {
  final name = sanitizeFileName(value);
  if (name == '.' || name == '..') return '';
  if (isWindowsReservedName(name)) return '';
  return name;
}

/// The two-digit track number used in a file name. Values at or above 100
/// keep all of their digits.
String twoDigit(int value) => value.toString().padLeft(2, '0');

/// The path of [song] relative to the sync folder, using forward slashes.
///
/// For example: `Test Artist/First Album (2019)/01 - Opening Track.mp3`.
///
/// [extension] overrides the extension derived from the song. The sync knows
/// the format it actually downloaded (`DownloadChoice.extension`, e.g. always
/// `.mp3` for a compressed transcode), which is authoritative over the
/// server-reported suffix: the layout name must match the bytes on disk.
String syncRelativePath(Song song, {String? extension}) =>
    '${syncDirectoryFor(song)}/${_fileName(song, extension)}';

/// The directory part of [syncRelativePath] only, without a leading or
/// trailing slash.
///
/// A multi-disc release inserts a `Disc N` directory when [Song.discNr] is
/// greater than one; disc one and discs without a number get no extra level.
String syncDirectoryFor(Song song) {
  final segments = <String>[_albumArtist(song), _albumDirectory(song)];
  final disc = song.discNr;
  if (disc != null && disc > 1) {
    segments.add('Disc $disc');
  }
  return segments.join('/');
}

String _albumArtist(Song song) {
  final artists = song.artists;
  if (artists.isNotEmpty) {
    final name = sanitizeSyncComponent(artists.first.name);
    if (name.isNotEmpty) return name;
  }
  final displayArtist = sanitizeSyncComponent(song.displayArtist);
  return displayArtist.isEmpty ? 'Unknown Artist' : displayArtist;
}

String _albumDirectory(Song song) {
  final name = sanitizeSyncComponent(song.album?.name ?? '');
  final album = name.isEmpty ? 'Unknown Album' : name;
  final year = song.releaseDate?.year ?? song.originalDate?.year;
  return year == null ? album : '$album ($year)';
}

String _fileName(Song song, String? extension) {
  final trackNr = song.trackNr == null ? '00' : twoDigit(song.trackNr!);
  var title = sanitizeSyncComponent(song.title);
  if (title.isEmpty) title = sanitizeSyncComponent(song.id);
  if (title.isEmpty) title = 'Unknown Title';
  return '$trackNr - $title${extension ?? _extension(song)}';
}

String _extension(Song song) {
  final suffix = song.suffix?.trim().toLowerCase();
  if (suffix != null && _knownSuffixes.contains(suffix)) return '.$suffix';
  switch (_normalizedContentType(song.contentType)) {
    case 'audio/opus':
      return '.opus';
    case 'audio/ogg':
      return '.ogg';
    case 'audio/aac' || 'audio/mp4':
      return '.m4a';
    case 'audio/mpeg' || 'audio/mp3' || 'audio/x-mpeg' || 'audio/mpeg3':
      return '.mp3';
    case 'audio/flac' || 'audio/x-flac':
      return '.flac';
    default:
      return '.mp3';
  }
}

String? _normalizedContentType(String? contentType) =>
    contentType?.split(';').first.trim().toLowerCase();
