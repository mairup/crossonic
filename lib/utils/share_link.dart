/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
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
// canonical share host (SHARE_HOST, see app_host.dart), which every target
// configures with the same value — a link is user-facing, so it must open
// the production deployment even when the build that produced it runs
// against the dev one.

String albumShareLink(String albumId) =>
    _routeLink("release", scopeRawId(albumId));

String artistShareLink(String artistId) =>
    _routeLink("artist", scopeRawId(artistId));

String playlistShareLink(String playlistId) =>
    _routeLink("playlist", scopeRawId(playlistId));

String songShareLink(String songId) => _routeLink("song", scopeRawId(songId));

/// Shares the item's internal app link.
///
/// Native builds open the system share sheet. Web has no reliable share sheet
/// (navigator.share is gated per browser and per origin, and its dismissal is
/// invisible to the user), and neither does Linux: share_plus has no share
/// sheet there, its only implementation builds a `mailto:?body=<link>` URI and
/// hands it to url_launcher, which opens an email compose window or, where the
/// mailto handler is a browser, nothing usable at all. On both platforms the
/// link is copied to the clipboard and shown in a toast instead: the action
/// always has a visible result.
Future<void> shareItem(BuildContext context, String url) async {
  // a build with no configured app host produces no link, so sharing is a
  // no-op rather than an empty string handed to the sheet
  if (url.isEmpty) return;
  if (kIsWeb || defaultTargetPlatform == TargetPlatform.linux) {
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      Toast.show(context, "Link copied: $url");
    }
    return;
  }
  // every call site is fire-and-forget, so a failed share sheet must not
  // surface as an unhandled async error
  try {
    await SharePlus.instance.share(ShareParams(text: url));
  } catch (_) {
    if (context.mounted) {
      Toast.show(context, "Could not share the link");
    }
  }
}

String _routeLink(String route, String id) {
  // no APP_HOST in the build means no canonical domain to point at
  if (!kIsWeb && appShareHost.isEmpty) return "";
  // ids are namespaced `<serverId>:<rawId>` where serverId is this device's
  // random registry id. A link handed to another person or device must not
  // carry it: that server does not exist there, so the receiver resolves the
  // raw id against their own active server instead.
  final rawId = scopeRawId(id);
  final base = kIsWeb
      ? Uri(scheme: Uri.base.scheme, host: Uri.base.host, port: Uri.base.port)
      : Uri(scheme: "https", host: appShareHost);
  // pathSegments percent-encodes path-reserved characters. Navidrome song ids
  // contain "/", which must stay inside one segment so the link never has
  // extra path parts to split on at parse time.
  return base.replace(pathSegments: [route, rawId]).toString();
}
