/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

@TestOn('browser')
library;

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/routing/router.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

PageRouteInfo? _findByName(PageRouteInfo route, String name) {
  if (route.routeName == name) return route;
  for (final child in route.initialChildren ?? const []) {
    final found = _findByName(child, name);
    if (found != null) return found;
  }
  return null;
}

/// The scoped-id reload bug is web-only: on the browser `package:path` runs
/// in url style, where a `:`-bearing segment reads as a scheme-bearing URL
/// and join() drops every segment before it, so the app-written address
/// `/release/<uuid>:<id>` lost its kind segment and reloaded to home. The
/// VM suite cannot catch that (posix join keeps the segment), so the
/// contract is pinned here against the platform that actually broke.
void main() {
  const scopedRelease =
      '550e8400-e29b-41d4-a716-446655440000:5D0mLXk5bnMMudM39o8RNY';
  const scopedArtist =
      '550e8400-e29b-41d4-a716-446655440000:5D0mLXk5bnMMudM39o8RNY';
  const scopedPlaylist =
      '550e8400-e29b-41d4-a716-446655440000:6QzMHMo3TU7RTxXDT7CYhG';

  late AppRouter router;

  setUp(() {
    router = AppRouter(authRepository: MockAuthRepository());
  });

  test('scoped share ids keep their kind segment on the browser', () {
    expect(
      shareLinkTabPath('/release/$scopedRelease'),
      '/home/release/$scopedRelease',
    );
    expect(
      shareLinkTabPath('/artist/$scopedArtist'),
      '/home/artist/$scopedArtist',
    );
    expect(
      shareLinkTabPath('/playlist/$scopedPlaylist'),
      '/home/playlist/$scopedPlaylist',
    );
    // a percent-encoded colon (some browsers and tools encode ':') keeps
    // the kind segment too
    const encoded =
        '550e8400-e29b-41d4-a716-446655440000%3A5D0mLXk5bnMMudM39o8RNY';
    expect(shareLinkTabPath('/release/$encoded'), '/home/release/$encoded');
    // raw-id share links are unaffected by the colon hazard
    expect(shareLinkTabPath('/release/abc'), '/home/release/abc');
  });

  test('scoped share links resolve to their detail route on the browser', () {
    final album = router
        .shareLinkRoutes('/release/$scopedRelease')!
        .map((r) => _findByName(r, AlbumRoute.name))
        .nonNulls
        .single;
    expect(album.rawPathParams, containsPair('id', scopedRelease));

    final artist = router
        .shareLinkRoutes('/artist/$scopedArtist')!
        .map((r) => _findByName(r, ArtistRoute.name))
        .nonNulls
        .single;
    expect(artist.rawPathParams, containsPair('id', scopedArtist));

    final playlist = router
        .shareLinkRoutes('/playlist/$scopedPlaylist')!
        .map((r) => _findByName(r, PlaylistRoute.name))
        .nonNulls
        .single;
    expect(playlist.rawPathParams, containsPair('id', scopedPlaylist));
  });
}