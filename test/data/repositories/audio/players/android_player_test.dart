/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/audio/players/android_player.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/settings/workarounds.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:file/file.dart' as filepkg;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockMethodChannelService extends Mock implements MethodChannelService {}

class MockCoverRepository extends Mock implements CoverRepository {}

class MockSettingsRepository extends Mock implements SettingsRepository {}

class MockKeyValueRepository extends Mock implements KeyValueRepository {}

class FakeLocalSongSource implements LocalSongSource {
  @override
  bool isDownloaded(String id) => false;

  @override
  String? getPath(String id) => null;
}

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
  late MockMethodChannelService channel;
  late MockCoverRepository coverRepo;
  late MockSettingsRepository settings;
  late EventCallback onEvent;

  setUp(() {
    channel = MockMethodChannelService();
    // The player registers its event listener on construction; capturing it
    // lets the test feed native events through the real callback.
    when(() => channel.addEventListener(any()))
        .thenAnswer((i) => onEvent = i.positionalArguments[0] as EventCallback);
    when(() => channel.removeEventListener(any())).thenReturn(null);
    when(() => channel.invokeMethod(any(), any()))
        .thenAnswer((_) async => null);
    coverRepo = MockCoverRepository();
    when(() => coverRepo.getFileFromCache(any())).thenAnswer((_) async => null);
    when(() => coverRepo.getSingleFile(any()))
        .thenAnswer((_) => Completer<filepkg.File>().future);
    settings = MockSettingsRepository();
    when(() => settings.workarounds).thenReturn(
      WorkaroundSettings(keyValueRepository: MockKeyValueRepository()),
    );
  });

  Future<AudioPlayerAndroid> configured() async {
    final player = AudioPlayerAndroid(
      methodChannel: channel,
      coverRepository: coverRepo,
      settings: settings,
      downloader: FakeLocalSongSource(),
    );
    await player.configureServerURL(
      streamUriFor: (_) => Uri.parse("https://crossonic.example/rest/stream"),
      coverUriFor: (_) =>
          Uri.parse("https://crossonic.example/rest/getCoverArt"),
      supportsTimeOffset: true,
      supportsTimeOffsetMs: true,
    );
    return player;
  }

  test("playerError naming the current song emits unplayableMedia", () async {
    final player = await configured();
    final unplayable = <String>[];
    player.unplayableMedia.listen((song) => unplayable.add(song.id));
    await player.setCurrent(makeSong("1"), next: makeSong("2"));

    onEvent("playerError", {"mediaId": "1"});
    await Future.delayed(Duration.zero);

    expect(unplayable, ["1"]);
  });

  test("playerError naming the next song emits unplayableMedia", () async {
    final player = await configured();
    final unplayable = <String>[];
    player.unplayableMedia.listen((song) => unplayable.add(song.id));
    await player.setCurrent(makeSong("1"), next: makeSong("2"));

    onEvent("playerError", {"mediaId": "2"});
    await Future.delayed(Duration.zero);

    expect(unplayable, ["2"]);
  });

  test(
    "playerError for an unresolvable media id falls back to the current song",
    () async {
      final player = await configured();
      final unplayable = <String>[];
      player.unplayableMedia.listen((song) => unplayable.add(song.id));
      await player.setCurrent(makeSong("1"), next: makeSong("2"));

      // The Java side reports the id of the item the player was loading. An id
      // the notifiers no longer name is that entry, so it must reach the app as
      // the current song, not be dropped.
      onEvent("playerError", {"mediaId": "3"});
      await Future.delayed(Duration.zero);

      expect(unplayable, ["1"]);
    },
  );

  test("playerError with no data is ignored", () async {
    final player = await configured();
    final unplayable = <String>[];
    player.unplayableMedia.listen((song) => unplayable.add(song.id));
    await player.setCurrent(makeSong("1"), next: makeSong("2"));

    onEvent("playerError", null);
    await Future.delayed(Duration.zero);

    expect(unplayable, isEmpty);
  });
}
