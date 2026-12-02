/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crypto/crypto.dart';

String normalize(String s) => s.trim().toLowerCase();

String _sha256Hex(String input) =>
    sha256.convert(utf8.encode(input)).toString();

String localAlbumId(String album, String albumArtist) =>
    "a-${_sha256Hex("${normalize(album)}\n${normalize(albumArtist)}")}";

String localArtistId(String artist) => "r-${_sha256Hex(normalize(artist))}";
