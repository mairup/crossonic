/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// web ships with flutter_web_plugins as a transitive dependency; reading the
// document needs the browser binding it exposes
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

/// The deployment root the app was served from: index.html's `<base href>`
/// resolved against the current location, always ending in a slash.
///
/// The route in the address bar is deliberately ignored — a deep link like
/// `/auth/connect` would otherwise fold the route into the directory that
/// config.json is fetched from.
Uri webAppBaseUri() {
  final href = web.document.querySelector('base')?.getAttribute('href') ?? '';
  final base = Uri.base.resolve(href.isEmpty ? '/' : href);
  return base.path.endsWith('/') ? base : base.replace(path: '${base.path}/');
}
