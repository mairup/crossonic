/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the share link listener skips the cold-start link', () async {
    // app_links' Android plugin pushes the launch intent into the stream
    // when it is subscribed, so the cold-start link arrives twice: once as
    // the initial RouteInformation (the router's deep-link builder handles
    // it) and once in the stream. The second delivery must not navigate.
    final controller = StreamController<Uri>();
    final received = <Uri>[];
    final coldStart = Uri.parse('https://crossonic.mairup.space/release/abc');

    listenShareLinks(controller.stream, coldStart, received.add);
    controller.add(coldStart);
    controller.add(Uri.parse('https://crossonic.mairup.space/artist/x'));

    await Future.delayed(Duration.zero);

    expect(received, [Uri.parse('https://crossonic.mairup.space/artist/x')]);
    await controller.close();
  });

  test('a listener without a cold-start link delivers every link', () async {
    final controller = StreamController<Uri>();
    final received = <Uri>[];

    listenShareLinks(controller.stream, null, received.add);
    controller.add(Uri.parse('https://crossonic.mairup.space/artist/x'));

    await Future.delayed(Duration.zero);

    expect(received.length, 1);
    await controller.close();
  });

  test('a runtime link that repeats the cold-start link is skipped', () async {
    // the app is already on the cold-start target, so re-delivering the
    // same uri must not rebuild the stack
    final controller = StreamController<Uri>();
    final received = <Uri>[];
    final link = Uri.parse('https://crossonic.mairup.space/release/abc');

    listenShareLinks(controller.stream, link, received.add);
    controller.add(link);
    controller.add(Uri.parse('https://crossonic.mairup.space/artist/x'));

    await Future.delayed(Duration.zero);

    expect(received, [Uri.parse('https://crossonic.mairup.space/artist/x')]);
    await controller.close();
  });
}
