/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// web ships as a transitive dependency of flutter_web_plugins; the download
// needs a real anchor element in the document
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

/// Hands [url] to the browser as a download named [filename].
///
/// An anchor with a `download` attribute is the only way to name the saved
/// file: navigating to the URL would open the track in the browser's player
/// instead of saving it. A cross-origin [url] keeps the server's own
/// Content-Disposition name, so the name is a suggestion, not a guarantee.
bool saveFile(String url, String filename) {
  final anchor = web.document.createElement('a') as web.HTMLAnchorElement
    ..href = url
    ..download = filename
    ..style.display = 'none';
  web.document.body!.append(anchor);
  try {
    anchor.click();
  } finally {
    anchor.remove();
  }
  return true;
}
