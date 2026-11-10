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
  test('the listener delivers the launch link', () async {
    // Flutter reports '/' as the initial route on Android, so a cold-start
    // link reaches the app only as the first event app_links emits when the
    // stream is subscribed. It must be handled, not skipped.
    final controller = StreamController<Uri>();
    final received = <Uri>[];
    final coldStart = Uri.parse('https://crossonic.mairup.space/release/abc');

    listenShareLinks(controller.stream, received.add);
    controller.add(coldStart);
    controller.add(Uri.parse('https://crossonic.mairup.space/artist/x'));

    await Future.delayed(Duration.zero);

    expect(
      received,
      [coldStart, Uri.parse('https://crossonic.mairup.space/artist/x')],
    );
    await controller.close();
  });

  test('a link that repeats a delivered one is delivered again', () async {
    // the user can have left the target page in the meantime, so a repeated
    // share of the same link must navigate again
    final controller = StreamController<Uri>();
    final received = <Uri>[];
    final link = Uri.parse('https://crossonic.mairup.space/release/abc');

    listenShareLinks(controller.stream, received.add);
    controller.add(link);
    controller.add(link);

    await Future.delayed(Duration.zero);

    expect(received, [link, link]);
    await controller.close();
  });
}
