/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// The canonical host of the app's own share and deep links. It is build
// configuration, never a literal: the pipeline builds every target with
// `--dart-define-from-file config/app_host[.prod].json`, which defines
// APP_HOST, and android/app/build.gradle parses the SAME file to fill the
// manifestPlaceholders that set the intent-filter host in
// AndroidManifest.xml. The link builder and the intent filter are then the
// same host by construction, which is the invariant a mismatch breaks: a
// share link pointing at a host the app does not claim opens the browser.
//
// The third consumer is server-side: the deployment at this host must serve
// /.well-known/assetlinks.json declaring the fork signing cert for
// org.crossonic.app, otherwise Android treats the domain as unverified.
//
// A build with no define has no canonical host. The Android manifest falls
// back to the dev config, and share_link.dart produces no link on native.
const String appShareHost = String.fromEnvironment('APP_HOST');
