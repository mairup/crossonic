/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/routing/router.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('shareLinkFromLocation', () {
    test('a share link address is resolved for the router', () {
      expect(
        shareLinkFromLocation(
          Uri.parse('https://crossonic.mairup.space/release/mx1kQv9p'),
        )?.path,
        '/release/mx1kQv9p',
      );
      expect(
        shareLinkFromLocation(
          Uri.parse('https://crossonic.mairup.space/artist/ar7z'),
        ),
        isNotNull,
      );
      expect(
        shareLinkFromLocation(
          Uri.parse('https://crossonic.mairup.space/playlist/42'),
        ),
        isNotNull,
      );
    });

    test('an encoded song id stays one segment', () {
      expect(
        shareLinkFromLocation(
          Uri.parse('https://crossonic.mairup.space/song/mx1kQv9p%2F3'),
        )?.path,
        '/song/mx1kQv9p%2F3',
      );
    });

    test('addresses that are not share links are left alone', () {
      for (final url in [
        'https://crossonic.mairup.space/',
        'https://crossonic.mairup.space/rest/ping.view',
        'https://crossonic.mairup.space/release',
        'https://crossonic.mairup.space/playlist/create',
        'https://crossonic.mairup.space/home/release/mx1kQv9p',
      ]) {
        expect(shareLinkFromLocation(Uri.parse(url)), isNull, reason: url);
      }
    });
  });
}
