/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';

// Internal share links: plain https URLs that reuse the app's own router
// paths, so opening one lands the app on the item page. A link is a pointer
// to an item, not a server object: no query parameters, no share records,
// no expiry. Web builds use the app's own origin; native builds use the
// canonical deep-link domain, which is registered in the Android intent
// filter and in the assetlinks.json served by the web deployment.

String albumShareLink(String albumId) => _routeLink("release", albumId);

String artistShareLink(String artistId) => _routeLink("artist", artistId);

String playlistShareLink(String playlistId) =>
    _routeLink("playlist", playlistId);

String songShareLink(String songId) => _routeLink("song", songId);

/// Opens the system share sheet with the item's internal app link.
Future<void> shareItem(String url) =>
    SharePlus.instance.share(ShareParams(text: url));

final _canonicalBase = Uri(scheme: "https", host: "crossonic.mairup.space");

String _routeLink(String route, String id) {
  final base = kIsWeb
      ? Uri(scheme: Uri.base.scheme, host: Uri.base.host, port: Uri.base.port)
      : _canonicalBase;
  // pathSegments percent-encodes path-reserved characters. Navidrome song ids
  // contain "/", which must stay inside one segment so the link never has
  // extra path parts to split on at parse time.
  return base.replace(pathSegments: [route, id]).toString();
}
