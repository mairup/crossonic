/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/utils/web_url_strategy.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
// web ships with flutter_web_plugins as a transitive dependency; reading
// window.location needs the browser binding it exposes
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

export 'package:flutter_web_plugins/url_strategy.dart' show setUrlStrategy;

/// Flutter's path URL strategy with the tab prefix stripped from the URL
/// the router writes, so the address bar carries only the canonical path.
///
/// The base default construction uses the browser location with
/// `includeHash: false`, which is exactly the canonical form: the address
/// stays free of the `#` Flutter's default hash strategy appends. Everything
/// else, including history handling, is inherited.
class CanonicalPathUrlStrategy extends PathUrlStrategy {
  /// Optional platform location, forwarded to the base for tests; the default
  /// construction uses the browser location.
  CanonicalPathUrlStrategy([super.platformLocation]);

  @override
  String prepareExternalUrl(String internalUrl) {
    return super.prepareExternalUrl(canonicalWebPath(internalUrl));
  }
}

/// The path the installed URL strategy parses for the current location (the
/// deployment's base href is stripped), for the report-suppression check.
String? currentBrowserPath() => urlStrategy?.getPath();

/// The address the page was opened with, read before the URL strategy is
/// installed: [CanonicalPathUrlStrategy] is a [PathUrlStrategy], which strips
/// the hash from the location at construction, so a legacy `/#/release/<id>`
/// shared URL loses its target. Capturing the raw location first keeps the
/// fragment for the deep-link builder's legacy branch.
Uri? initialBrowserLocation() => Uri.parse(web.window.location.href);
