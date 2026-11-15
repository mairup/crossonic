/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/subsonic/models/song.dart';

/// The muted second line the download chooser shows under a song's title:
/// `Artist · Album`, either part alone when the other one is missing, and null
/// when the song carries neither so the card keeps the title alone.
///
/// Tags are free text, so every part is trimmed and empty parts are dropped —
/// a blank album must not leave a dangling separator in the card.
String? downloadSubtitle(Song song) {
  final artist = song.displayArtist.trim();
  final album = (song.album?.name ?? "").trim();
  final parts = [if (artist.isNotEmpty) artist, if (album.isNotEmpty) album];
  if (parts.isEmpty) return null;
  return parts.join(" · ");
}
