/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/web_config/web_server_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseWebServerConfig', () {
    test('parses a valid multi-server config', () {
      final config = parseWebServerConfig({
        'servers': [
          {'url': 'https://one.example.com', 'label': 'One'},
          {'url': 'https://two.example.com', 'label': 'Two'},
        ],
      });

      expect(config, isNotNull);
      expect(config!.servers.map((s) => s.url), [
        'https://one.example.com',
        'https://two.example.com',
      ]);
      expect(config.servers.map((s) => s.label), ['One', 'Two']);
      expect(config.lock, isFalse);
    });

    test('defaults the label to the host when missing or empty', () {
      final config = parseWebServerConfig({
        'servers': [
          {'url': 'https://one.example.com'},
          {'url': 'https://two.example.com', 'label': ''},
        ],
      });

      expect(config!.servers.map((s) => s.label), [
        'one.example.com',
        'two.example.com',
      ]);
    });

    test('the entry marked default wins as defaultServer', () {
      final config = parseWebServerConfig({
        'servers': [
          {'url': 'https://one.example.com', 'label': 'One'},
          {'url': 'https://two.example.com', 'label': 'Two', 'default': true},
        ],
      });

      expect(config!.defaultServer.url, 'https://two.example.com');
      expect(config.defaultServer.label, 'Two');
    });

    test('without a marked default the first entry is the default', () {
      final config = parseWebServerConfig({
        'servers': [
          {'url': 'https://one.example.com', 'label': 'One'},
          {'url': 'https://two.example.com', 'label': 'Two'},
        ],
      });

      expect(config!.defaultServer.url, 'https://one.example.com');
    });

    test('the first entry marked default wins', () {
      final config = parseWebServerConfig({
        'servers': [
          {'url': 'https://one.example.com', 'default': true},
          {'url': 'https://two.example.com', 'default': true},
        ],
      });

      expect(config!.defaultServer.url, 'https://one.example.com');
    });

    test('lock defaults to false and is read when true', () {
      final unlocked = parseWebServerConfig({
        'servers': [
          {'url': 'https://one.example.com'},
        ],
      });
      final locked = parseWebServerConfig({
        'servers': [
          {'url': 'https://one.example.com'},
        ],
        'lock': true,
      });

      expect(unlocked!.lock, isFalse);
      expect(locked!.lock, isTrue);
    });

    test('returns null for non-map input', () {
      expect(parseWebServerConfig(null), isNull);
      expect(parseWebServerConfig('config'), isNull);
      expect(parseWebServerConfig([1, 2, 3]), isNull);
    });

    test('returns null for a missing or empty servers list', () {
      expect(parseWebServerConfig({}), isNull);
      expect(parseWebServerConfig({'servers': null}), isNull);
      expect(parseWebServerConfig({'servers': <Object>[]}), isNull);
    });

    test('skips entries that are not maps', () {
      final config = parseWebServerConfig({
        'servers': [
          'nope',
          {'url': 'https://one.example.com', 'label': 'One'},
        ],
      });

      expect(config!.servers.length, 1);
      expect(config.servers.single.label, 'One');
    });

    test('returns null when nothing is usable', () {
      expect(
        parseWebServerConfig({
          'servers': [
            {'url': 'ftp://one.example.com'},
            {'url': 'https://'},
            {'url': 42},
            {'label': 'no url'},
          ],
        }),
        isNull,
      );
    });

    test('skips entries with non-http(s) urls, leaving usable ones', () {
      final config = parseWebServerConfig({
        'servers': [
          {'url': 'ftp://one.example.com', 'label': 'Ftp'},
          {'url': 'https://two.example.com', 'label': 'Two'},
        ],
      });

      expect(config!.servers.map((s) => s.label), ['Two']);
    });

    test('skips urls without a host', () {
      final config = parseWebServerConfig({
        'servers': [
          {'url': 'https://', 'label': 'NoHost'},
          {'url': 'https://two.example.com', 'label': 'Two'},
        ],
      });

      expect(config!.servers.map((s) => s.label), ['Two']);
    });
  });

  group('nativeServerConfig', () {
    test('offers every claimed host as https, first as the default', () {
      final config = nativeServerConfig([
        'crossonic.example.com',
        'music.example.com',
      ]);

      expect(config, isNotNull);
      expect(config!.servers.map((s) => s.url), [
        'https://crossonic.example.com',
        'https://music.example.com',
      ]);
      expect(config.servers.map((s) => s.label), [
        'crossonic.example.com',
        'music.example.com',
      ]);
      expect(config.defaultServer.url, 'https://crossonic.example.com');
      expect(config.lock, isFalse);
    });

    test('a build with no claimed host keeps the free-text field', () {
      expect(nativeServerConfig(const []), isNull);
      expect(nativeServerConfig(const ['']), isNull);
    });

    test('a host that cannot make a URL is skipped', () {
      final config = nativeServerConfig(['', 'music.example.com']);

      expect(config!.servers.map((s) => s.url), ['https://music.example.com']);
    });
  });
}
