/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/players/mediakit_player.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

Song makeSong(String id) => Song(
  id: id,
  coverId: "cover-$id",
  title: "Song $id",
  displayArtist: "Artist",
  artists: const [],
  album: null,
  genres: const [],
  duration: null,
  bpm: null,
  trackNr: null,
  discNr: null,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
);

void main() {
  const streamUrl =
      "https://crossonic.example/rest/stream?id=next"
      "&maxBitRate=256&c=crossonic&f=json&v=1.15.0&u=mai&t=xxx&s=xxx";

  test("a failed stream URL is attributed to its song", () {
    final next = makeSong("next");

    expect(
      failedMediaSong("Failed to open $streamUrl", [makeSong("current"), next]),
      same(next),
    );
  });

  test("a stream URL without further parameters names its song", () {
    final next = makeSong("next");

    expect(
      failedMediaSong(
        "Failed to open https://crossonic.example/rest/stream?id=next",
        [next],
      ),
      same(next),
    );
  });

  test("an error without a media URL names no song", () {
    expect(
      failedMediaSong(
        "tcp: Failed to resolve hostname crossonic.example: "
        "Name or service not known",
        [makeSong("next")],
      ),
      isNull,
    );
  });

  test("a local file failure names no song", () {
    expect(
      failedMediaSong("Failed to open file:///home/mai/downloaded_songs/next", [
        makeSong("next"),
      ]),
      isNull,
    );
  });

  test("an id that only prefixes the failed one is not matched", () {
    // "nex" is not the song the URL names; a substring match would blame the
    // wrong queue entry.
    expect(
      failedMediaSong("Failed to open $streamUrl", [makeSong("nex")]),
      isNull,
    );
  });
}
