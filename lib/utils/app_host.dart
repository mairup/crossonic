/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// The hosts of the app's own share and deep links. Both are build
// configuration, never a literal: the pipeline builds every target with
// `--dart-define-from-file config/app_host[.prod].json`, which defines
// APP_HOST and SHARE_HOST, and android/app/build.gradle parses the SAME file
// to fill the manifestPlaceholders that set the intent-filter hosts in
// AndroidManifest.xml.
//
// Two different questions, deliberately not one value:
//
// * SHARE_HOST is what a share link carries: the canonical, user-facing host,
//   identical in every target, because a link someone sends must open the
//   production deployment no matter which build produced it. A beta build
//   claims the dev host for its own deep links, and sharing that host hands
//   the recipient a link into the test deployment.
// * APP_HOST (+ ALT_HOST) is what a build claims in its Android intent
//   filter. The beta builds claim the canonical host as well, so a link they
//   themselves hand out opens the app that produced it.
//
// A claimed host must serve /.well-known/assetlinks.json with the fork
// signing cert for org.crossonic.app, otherwise Android treats the domain as
// unverified and hands the link to the browser.
//
// A build with no defines has no canonical host. The Android manifest falls
// back to the dev config, and share_link.dart produces no link on native.
const String _appHost = String.fromEnvironment('APP_HOST');
const String _altHost = String.fromEnvironment('ALT_HOST');
const String _shareHost = String.fromEnvironment('SHARE_HOST');

/// The host every share link carries: the canonical user-facing deployment.
///
/// Falls back to [APP_HOST] for a build configured the pre-split way, so such
/// a build still links a host it claims instead of dropping its shares.
const String appShareHost = _shareHost != '' ? _shareHost : _appHost;

/// The hosts this build claims, in claim order and without a scheme: the
/// primary [APP_HOST], then [ALT_HOST] when it names a different host. Empty
/// for a build made with no defines. The native server picker offers these.
List<String> get appClaimedHosts {
  final hosts = <String>[];
  for (final host in [_appHost, _altHost]) {
    if (host.isEmpty || hosts.contains(host)) continue;
    hosts.add(host);
  }
  return hosts;
}
