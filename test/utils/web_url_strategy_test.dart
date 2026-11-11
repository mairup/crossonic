/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/utils/web_url_strategy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('canonicalWebPath', () {
    test('the home tab root is the app root', () {
      expect(canonicalWebPath('/home'), '/');
    });

    test('browse and playlists tab roots stay', () {
      expect(canonicalWebPath('/browse'), '/browse');
      expect(canonicalWebPath('/playlists'), '/playlists');
    });

    test('tab-prefixed detail paths lose the tab segment', () {
      expect(canonicalWebPath('/home/release/abc'), '/release/abc');
      expect(canonicalWebPath('/browse/artist/xyz'), '/artist/xyz');
      expect(canonicalWebPath('/playlists/playlist/42'), '/playlist/42');
      expect(canonicalWebPath('/home/song/s09'), '/song/s09');
    });

    test('a percent-encoded song id stays one verbatim segment', () {
      // Navidrome song ids contain '/' encoded as %2F; the remainder is
      // never split, so the encoded slash survives in the address
      expect(canonicalWebPath('/home/song/12%2F34'), '/song/12%2F34');
      expect(canonicalWebPath('/home/song/mx1kQv9p%2F3'), '/song/mx1kQv9p%2F3');
    });

    test('internal playlist routes lose the tab prefix too', () {
      expect(canonicalWebPath('/home/playlist/create'), '/playlist/create');
      expect(canonicalWebPath('/home/playlist'), '/playlist');
      expect(
        canonicalWebPath('/playlists/playlist/update/5'),
        '/playlist/update/5',
      );
    });

    test('top-level routes pass through unchanged', () {
      for (final path in [
        '/auth/connect',
        '/auth/login',
        '/queue',
        '/queue/select',
        '/lyrics',
        '/cast',
        '/settings',
        '/settings/appearance',
        '/settings/debug/logs',
      ]) {
        expect(canonicalWebPath(path), path);
      }
    });

    test('query and fragment survive unchanged', () {
      expect(canonicalWebPath('/home?x=1'), '/?x=1');
      expect(canonicalWebPath('/home#frag'), '/#frag');
      expect(
        canonicalWebPath('/home/release/abc?x=1#frag'),
        '/release/abc?x=1#frag',
      );
      expect(canonicalWebPath('/settings?x=1'), '/settings?x=1');
      expect(canonicalWebPath('/browse#frag'), '/browse#frag');
    });

    test('unknown paths pass through', () {
      expect(canonicalWebPath('/foo/bar'), '/foo/bar');
      // a tab prefix that is not followed by a detail prefix stays
      expect(canonicalWebPath('/home/xyz'), '/home/xyz');
      expect(canonicalWebPath('/home/releases'), '/home/releases');
    });

    test('every input returns a valid path', () {
      // total: no input throws, the root and non-paths pass through
      for (final path in ['', '/', '#frag', '?x=1', 'home/release/x']) {
        expect(canonicalWebPath(path), path);
      }
    });
  });
}
