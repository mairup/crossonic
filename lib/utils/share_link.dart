/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/common/toast.dart';
import 'package:crossonic/utils/app_host.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

// Internal share links: plain https URLs that reuse the app's own router
// paths, so opening one lands the app on the item page. A link is a pointer
// to an item, not a server object: no query parameters, no share records,
// no expiry. Web builds use the app's own origin; native builds use the
// canonical deep-link domain, which is the build-time APP_HOST (see
// app_host.dart), registered in the Android intent filter and in the
// assetlinks.json served by the web deployment at that host.

String albumShareLink(String albumId) => _routeLink("release", albumId);

String artistShareLink(String artistId) => _routeLink("artist", artistId);

String playlistShareLink(String playlistId) =>
    _routeLink("playlist", playlistId);

String songShareLink(String songId) => _routeLink("song", songId);

/// Shares the item's internal app link.
///
/// Native builds open the system share sheet. On web there is no reliable
/// share sheet (navigator.share is gated per browser and per origin, and its
/// dismissal is invisible to the user), so the link is copied to the clipboard
/// and shown in a toast: the action always has a visible result on web.
Future<void> shareItem(BuildContext context, String url) async {
  // a build with no configured app host produces no link, so sharing is a
  // no-op rather than an empty string handed to the sheet
  if (url.isEmpty) return;
  if (kIsWeb) {
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      Toast.show(context, "Link copied: $url");
    }
    return;
  }
  await SharePlus.instance.share(ShareParams(text: url));
}

String _routeLink(String route, String id) {
  // no APP_HOST in the build means no canonical domain to point at
  if (!kIsWeb && appShareHost.isEmpty) return "";
  final base = kIsWeb
      ? Uri(scheme: Uri.base.scheme, host: Uri.base.host, port: Uri.base.port)
      : Uri(scheme: "https", host: appShareHost);
  // pathSegments percent-encodes path-reserved characters. Navidrome song ids
  // contain "/", which must stay inside one segment so the link never has
  // extra path parts to split on at parse time.
  return base.replace(pathSegments: [route, id]).toString();
}
