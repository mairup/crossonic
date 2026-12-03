/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/audio/players/player.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeLocalSongSource implements LocalSongSource {
  final Map<String, String> paths;

  FakeLocalSongSource([this.paths = const {}]);

  @override
  bool isDownloaded(String id) => paths.containsKey(id);

  @override
  String? getPath(String id) => paths[id];
}

/// Minimal [AudioPlayer] that exposes the protected stream URL construction so
/// the tests can assert what the player would hand to mpv.
class TestAudioPlayer extends AudioPlayer {
  TestAudioPlayer({required super.downloader, this.filePlayback = true});

  final bool filePlayback;

  @override
  bool get supportsFilePlayback => filePlayback;

  Uri? streamUri(Song? song, {Duration? pos}) =>
      constructStreamUri(song, pos: pos);

  Uri? coverUri(Song? song) => constructCoverUri(song);

  @override
  Future<Duration> get position async => Duration.zero;

  @override
  Future<Duration> get bufferedPosition async => Duration.zero;

  @override
  Future<double> get volume async => 1;

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> applyReplayGain(double replayGain) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> seek(Duration pos) async {}
}

Song makeSong(String id, {String? coverId}) => Song(
  id: id,
  coverId: coverId ?? "cover-$id",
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
  const localPath =
      "/home/mai/.local/share/org.crossonic.app/downloaded_songs/song";

  TestAudioPlayer player({bool filePlayback = true}) {
    return TestAudioPlayer(
      downloader: FakeLocalSongSource({"downloaded": localPath}),
      filePlayback: filePlayback,
    );
  }

  Future<TestAudioPlayer> configured({bool filePlayback = true}) async {
    final p = player(filePlayback: filePlayback);
    await p.configureServerURL(
      streamUriFor: (_) =>
          Uri.parse("https://crossonic.example/rest/stream?c=crossonic"),
      coverUriFor: (_) =>
          Uri.parse("https://crossonic.example/rest/getCoverArt"),
      supportsTimeOffset: true,
      supportsTimeOffsetMs: true,
      maxBitRate: 256,
      format: "mp3",
    );
    return p;
  }

  test("a downloaded song plays from its local file", () async {
    final p = await configured();

    expect(p.streamUri(makeSong("downloaded")), Uri.file(localPath));
  });

  test("a downloaded song on Android SAF plays from its content URI", () async {
    const contentUri =
        "content://com.android.externalstorage.documents/tree/primary%3AMusic/document/primary%3AMusic%2Fs1";
    final p = TestAudioPlayer(
      downloader: FakeLocalSongSource({"saf": contentUri}),
      filePlayback: true,
    );
    await p.configureServerURL(
      streamUriFor: (_) =>
          Uri.parse("https://crossonic.example/rest/stream?c=crossonic"),
      coverUriFor: (_) =>
          Uri.parse("https://crossonic.example/rest/getCoverArt"),
      supportsTimeOffset: true,
      supportsTimeOffsetMs: true,
    );

    expect(p.streamUri(makeSong("saf")), Uri.parse(contentUri));
  });

  test(
    "a downloaded song plays from its local file at a resume position",
    () async {
      final p = await configured();

      // Resuming is a player concern for a local file: asking the server would
      // fail offline even though the song is already on disk.
      expect(
        p.streamUri(makeSong("downloaded"), pos: const Duration(seconds: 42)),
        Uri.file(localPath),
      );
    },
  );

  test("a song that is not downloaded streams from the server", () async {
    final p = await configured();

    final uri = p.streamUri(makeSong("streamed"));

    expect(uri!.scheme, "https");
    expect(uri.host, "crossonic.example");
    expect(uri.queryParameters["id"], "streamed");
    expect(uri.queryParameters["format"], "mp3");
    expect(uri.queryParameters["maxBitRate"], "256");
    expect(uri.queryParameters.containsKey("timeOffsetMs"), isFalse);
  });

  test("a streamed resume position becomes a server time offset", () async {
    final p = await configured();

    final uri = p.streamUri(
      makeSong("streamed"),
      pos: const Duration(milliseconds: 1500),
    );

    expect(uri!.scheme, "https");
    expect(uri.queryParameters["timeOffsetMs"], "1500");
  });

  test(
    "a platform without file playback keeps streaming downloaded songs",
    () async {
      final p = await configured(filePlayback: false);

      final uri = p.streamUri(makeSong("downloaded"));

      expect(uri!.scheme, "https");
      expect(uri.queryParameters["id"], "downloaded");
    },
  );

  test(
    "setCurrent and setNext report whether a local file is playing",
    () async {
      final p = await configured();

      await p.setCurrent(makeSong("downloaded"), next: makeSong("streamed"));
      expect(p.playingLocalFile, isTrue);

      await p.setCurrent(makeSong("streamed"), next: null);
      expect(p.playingLocalFile, isFalse);
    },
  );

  test("only a downloaded song is playable locally", () async {
    final p = await configured();

    expect(p.canPlayLocally(makeSong("downloaded")), isTrue);
    expect(p.canPlayLocally(makeSong("streamed")), isFalse);
  });

  test(
    "a platform without file playback cannot play anything locally",
    () async {
      final p = await configured(filePlayback: false);

      expect(p.canPlayLocally(makeSong("downloaded")), isFalse);
    },
  );

  test(
    "a namespaced song id streams with the raw id on the owning server",
    () async {
      final p = player(filePlayback: false);
      await p.configureServerURL(
        streamUriFor: (_) =>
            Uri.parse("https://b.example/rest/stream?c=crossonic"),
        coverUriFor: (_) => Uri.parse("https://b.example/rest/getCoverArt"),
        supportsTimeOffset: true,
        supportsTimeOffsetMs: true,
      );

      final uri = p.streamUri(makeSong("srvB:123"));

      expect(uri!.host, "b.example");
      expect(uri.path, "/rest/stream");
      expect(uri.queryParameters["id"], "123");
    },
  );

  test("an unscoped song id streams unchanged", () async {
    final p = player(filePlayback: false);
    await p.configureServerURL(
      streamUriFor: (_) =>
          Uri.parse("https://b.example/rest/stream?c=crossonic"),
      coverUriFor: (_) => Uri.parse("https://b.example/rest/getCoverArt"),
      supportsTimeOffset: true,
      supportsTimeOffsetMs: true,
    );

    final uri = p.streamUri(makeSong("123"));

    expect(uri!.queryParameters["id"], "123");
  });

  test("a namespaced cover id requests the raw cover id", () async {
    final p = player(filePlayback: false);
    await p.configureServerURL(
      streamUriFor: (_) =>
          Uri.parse("https://b.example/rest/stream?c=crossonic"),
      coverUriFor: (_) => Uri.parse("https://b.example/rest/getCoverArt"),
      supportsTimeOffset: true,
      supportsTimeOffsetMs: true,
    );

    final uri = p.coverUri(makeSong("srvB:123", coverId: "srvB:cov1"));

    expect(uri!.host, "b.example");
    expect(uri.queryParameters["id"], "cov1");
    expect(uri.queryParameters["size"], "512");
  });

  test("an unscoped cover id requests the cover id unchanged", () async {
    final p = player(filePlayback: false);
    await p.configureServerURL(
      streamUriFor: (_) =>
          Uri.parse("https://b.example/rest/stream?c=crossonic"),
      coverUriFor: (_) => Uri.parse("https://b.example/rest/getCoverArt"),
      supportsTimeOffset: true,
      supportsTimeOffsetMs: true,
    );

    final uri = p.coverUri(makeSong("123"));

    expect(uri!.queryParameters["id"], "cover-123");
    expect(uri.queryParameters["size"], "512");
  });

  test("a mixed queue signs each song with its own server", () async {
    // the player holds a per-song resolver, so a current song on A and a next
    // song on B each stream from the connection that owns it
    final p = player(filePlayback: false);
    await p.configureServerURL(
      streamUriFor: (song) => Uri.parse(
        song.id.startsWith("srvA:")
            ? "https://a.example/rest/stream?c=crossonic"
            : "https://b.example/rest/stream?c=crossonic",
      ),
      coverUriFor: (song) => Uri.parse(
        song.id.startsWith("srvA:")
            ? "https://a.example/rest/getCoverArt"
            : "https://b.example/rest/getCoverArt",
      ),
      supportsTimeOffset: false,
      supportsTimeOffsetMs: false,
    );

    final current = p.streamUri(makeSong("srvA:1"));
    final next = p.streamUri(makeSong("srvB:2"));

    expect(current!.host, "a.example");
    expect(next!.host, "b.example");
  });
}
