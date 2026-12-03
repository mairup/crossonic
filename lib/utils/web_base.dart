/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// The URL the app was served from, independent of the route in the address
// bar. On web this is the deployment root from index.html's <base href>, so
// files served next to index.html (config.json) are found from a deep link
// too. Off web there is no such thing as a served root, so Uri.base is the
// honest answer.

export 'web_base_noop.dart'
    if (dart.library.ui_web) 'web_base_web.dart'
    show webAppBaseUri;
