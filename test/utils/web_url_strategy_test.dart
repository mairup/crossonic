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

    test('create/update lose the tab prefix like every tab child', () {
      // every tab-child route has a tabless canonical address
      expect(canonicalWebPath('/home/playlist/create'), '/playlist/create');
      expect(
        canonicalWebPath('/playlists/playlist/update/5'),
        '/playlist/update/5',
      );
      expect(canonicalWebPath('/home/playlist'), '/playlist');
      expect(canonicalWebPath('/playlists/playlist/42'), '/playlist/42');
    });

    test('list routes lose the tab prefix and the list-page state', () {
      // the pages default mode/sort internally, so the query-free URL
      // renders the same page
      expect(
        canonicalWebPath('/home/releases?mode=recentlyAdded'),
        '/releases',
      );
      expect(
        canonicalWebPath('/browse/artists?sort=alphabetical'),
        '/artists',
      );
      expect(
        canonicalWebPath('/home/songs?mode=all&initialSeed=7'),
        '/songs',
      );
      expect(canonicalWebPath('/browse/genres'), '/genres');
      expect(canonicalWebPath('/browse/years'), '/years');
      expect(canonicalWebPath('/browse/bpm'), '/bpm');
    });

    test('every other query param and the fragment survive the drop', () {
      expect(
        canonicalWebPath('/home/releases?genre=rock&mode=x'),
        '/releases?genre=rock',
      );
      expect(canonicalWebPath('/home/releases?mode=x#frag'), '/releases#frag');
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

    test('non-tab paths pass through, any tab child loses the tab', () {
      expect(canonicalWebPath('/foo/bar'), '/foo/bar');
      // the router only writes tree paths, and every tab child of the tree
      // has a tabless canonical address
      expect(canonicalWebPath('/home/xyz'), '/xyz');
      expect(canonicalWebPath('/home/releases'), '/releases');
    });

    test('every input returns a valid path', () {
      // total: no input throws, the root and non-paths pass through
      for (final path in ['', '/', '#frag', '?x=1', 'home/release/x']) {
        expect(canonicalWebPath(path), path);
      }
    });
  });

  group('canonicalReportIsEngineUrl', () {
    test('a home report is suppressed when the engine shows the root', () {
      // the app is on the home tab, the browser already shows '/':
      // reporting would replace the entry the app is already on
      expect(canonicalReportIsEngineUrl('/home', '/'), isTrue);
    });

    test(
      'a detail report is suppressed when the engine shows its canonical',
      () {
        expect(
          canonicalReportIsEngineUrl('/home/release/x', '/release/x'),
          isTrue,
        );
      },
    );

    test(
      'a detail report is not suppressed when the engine shows the root',
      () {
        // the engine is at home, the app navigates to the item: the report
        // must proceed, this is the in-app navigation to a new destination
        expect(canonicalReportIsEngineUrl('/home/release/x', '/'), isFalse);
      },
    );

    test('a top-level report is suppressed when the engine matches it', () {
      expect(canonicalReportIsEngineUrl('/settings', '/settings'), isTrue);
    });

    test('a list-route report is suppressed when the engine shows its canonical', () {
      // the reported query is list-page state: the canonical form is the
      // tabless, query-free path the engine already shows
      expect(
        canonicalReportIsEngineUrl(
          '/home/releases?mode=recentlyAdded',
          '/releases',
        ),
        isTrue,
      );
    });

    test('a percent-encoded song id is compared verbatim', () {
      expect(
        canonicalReportIsEngineUrl('/home/song/12%2F34', '/song/12%2F34'),
        isTrue,
      );
      expect(
        canonicalReportIsEngineUrl('/home/song/12%2F34', '/song/12/34'),
        isFalse,
      );
    });

    test('a full report URL is judged by its path', () {
      expect(
        canonicalReportIsEngineUrl(
          'https://crossonic.mairup.space/home/release/x',
          '/release/x',
        ),
        isTrue,
      );
    });

    test('an engine URL with a query parameter is compared by its path', () {
      // messenger apps append tracking params to shared URLs; the path match
      // is what suppresses the duplicate entry
      expect(
        canonicalReportIsEngineUrl('/home/release/x', '/release/x?utm=1'),
        isTrue,
      );
    });

    test('a trailing slash is the same location', () {
      expect(
        canonicalReportIsEngineUrl('/home/release/x', '/release/x/'),
        isTrue,
      );
      expect(canonicalReportIsEngineUrl('/home', '/'), isTrue);
    });
  });
}
