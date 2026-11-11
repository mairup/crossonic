/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/utils/web_url_strategy.dart';
import 'package:flutter_web_plugins/url_strategy.dart';

export 'package:flutter_web_plugins/url_strategy.dart' show setUrlStrategy;

/// Flutter's path URL strategy with the tab prefix stripped from the URL
/// the router writes, so the address bar carries only the canonical path.
///
/// The default construction uses the browser location and no hash, which is
/// exactly the canonical form: `includeHash: false` keeps the address free
/// of the `#` Flutter's default hash strategy appends. Everything else,
/// including history handling, is inherited.
class CanonicalPathUrlStrategy extends PathUrlStrategy {
  CanonicalPathUrlStrategy() : super();

  @override
  String prepareExternalUrl(String internalUrl) {
    return super.prepareExternalUrl(canonicalWebPath(internalUrl));
  }
}

/// The path the installed URL strategy parses for the current location (the
/// deployment's base href is stripped), for the report-suppression check.
String? currentBrowserPath() => urlStrategy?.getPath();
