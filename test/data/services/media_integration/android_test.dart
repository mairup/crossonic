/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/services/media_integration/android.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockCoverRepository extends Mock implements CoverRepository {}

class FakeMethodChannelService extends Fake implements MethodChannelService {
  EventCallback? eventListener;

  final List<(String, Object?)> invocations = [];

  @override
  void addEventListener(EventCallback cb) => eventListener = cb;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    invocations.add((method, arguments));
    return null;
  }
}

MediaIntegrationAndroid createIntegration(MethodChannelService methodChannel) =>
    MediaIntegrationAndroid(
      methodChannel: methodChannel,
      coverRepo: MockCoverRepository(),
    );

void main() {
  test('updateFavorite passes the favorite state to the media session', () {
    final methodChannel = FakeMethodChannelService();
    final integration = createIntegration(methodChannel);

    integration.updateFavorite(true);
    integration.updateFavorite(false);

    expect(methodChannel.invocations, hasLength(2));
    expect(methodChannel.invocations[0].$1, "updateFavorite");
    expect(methodChannel.invocations[0].$2, {"favorite": true});
    expect(methodChannel.invocations[1].$1, "updateFavorite");
    expect(methodChannel.invocations[1].$2, {"favorite": false});
  });

  test('the favorite action of the notification toggles the favorite', () async {
    final methodChannel = FakeMethodChannelService();
    final integration = createIntegration(methodChannel);

    var toggled = 0;
    await integration.ensureInitialized(
      onPlay: () async {},
      onPause: () async {},
      onSeek: (_) async {},
      onPlayNext: () async {},
      onPlayPrev: () async {},
      onStop: () async {},
      onVolumeChanged: (_) async {},
      onLoopChanged: (_) async {},
      onFavoriteToggled: () async => toggled++,
      onVolumeUp: () async {},
      onVolumeDown: () async {},
    );

    methodChannel.eventListener!("toggleFavorite", null);
    await Future<void>.delayed(Duration.zero);

    expect(toggled, 1);
  });
}
