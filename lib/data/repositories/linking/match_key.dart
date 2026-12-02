/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crypto/crypto.dart';

final _whitespace = RegExp(r'\s+');

/// The normalized form of one match-key component: null becomes empty, text is
/// lowercased, whitespace runs collapse to a single space and the ends are
/// trimmed, so the same recording from either side hashes the same way.
String normalizeMatchComponent(String? s) {
  if (s == null) return '';
  return s.toLowerCase().replaceAll(_whitespace, ' ').trim();
}

/// The duration component in whole seconds. null becomes 0; otherwise the
/// rounding matches the local surface's `(ms + 500) ~/ 1000`.
int roundSeconds(int? durationMs) {
  if (durationMs == null) return 0;
  return (durationMs + 500) ~/ 1000;
}

/// The spec's normalized (artist, album, title, duration-rounded-to-seconds)
/// hash. The artist component falls back to album artist on BOTH sides (local:
/// artist ?? albumArtist; server: artist ?? displayAlbumArtist) so the key is
/// symmetric.
String computeMatchKey({
  String? artist,
  String? album,
  String? title,
  int? durationMs,
}) {
  final parts = [
    normalizeMatchComponent(artist),
    normalizeMatchComponent(album),
    normalizeMatchComponent(title),
    '${roundSeconds(durationMs)}',
  ];
  return sha256.convert(utf8.encode(parts.join('\u0001'))).toString();
}
