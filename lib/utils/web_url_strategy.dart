/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// The web client shows one canonical URL per location: no hash, no tab
// prefix, no list-page state. The router tree keeps the detail and list
// routes as tab children (the tab scaffold must survive), so the internal
// path the router writes carries a home/browse/playlists prefix that is an
// implementation detail and must never reach the address bar. This file maps
// the internal path to the canonical one on the OUTGOING side; incoming
// canonical URLs resolve through AppRouter.deepLink and shareLinkRoutes.

export 'web_url_strategy_noop.dart'
    if (dart.library.ui_web) 'web_url_strategy_web.dart'
    show
        CanonicalPathUrlStrategy,
        currentBrowserPath,
        initialBrowserLocation,
        setUrlStrategy;

const Set<String> _tabs = {'home', 'browse', 'playlists'};

const Set<String> _listStateParams = {'mode', 'sort', 'initialSeed'};

/// The canonical address for the internal path the router writes.
///
/// `/home` is the app root; `/browse` and `/playlists` are destinations,
/// so their tab roots stay. Every tab-child route loses the tab segment:
/// list routes, playlist create/update and detail paths all have a tabless
/// canonical address, the remainder stays verbatim: ids carry decoded `/`
/// from `%2F`, so the remainder is never split. The address bar carries the
/// path only: the list-page state (`mode`, `sort`, `initialSeed`) is
/// app-internal and the pages default it, so those query params are
/// dropped; every other query param and the fragment survive. Everything
/// else passes through.
String canonicalWebPath(String internalPath) {
  final boundary = _suffixBoundary(internalPath);
  final path = internalPath.substring(0, boundary);
  final suffix = internalPath.substring(boundary);
  if (!path.startsWith('/')) return internalPath;
  final tabEnd = path.indexOf('/', 1);
  final tab = tabEnd == -1 ? path.substring(1) : path.substring(1, tabEnd);
  if (!_tabs.contains(tab)) return internalPath;
  if (tabEnd == -1) {
    // tab root: home is the app root, browse and playlists are the
    // canonical address of their tab
    return tab == 'home' ? '/$suffix' : internalPath;
  }
  final rest = path.substring(tabEnd + 1);
  return '/$rest${_dropListStateQuery(suffix)}';
}

/// Drops the list-page state params from the suffix's query; every other
/// param and the fragment survive verbatim.
String _dropListStateQuery(String suffix) {
  final queryStart = suffix.indexOf('?');
  if (queryStart == -1) return suffix;
  final fragmentStart = suffix.indexOf('#');
  final queryEnd = fragmentStart == -1 ? suffix.length : fragmentStart;
  final kept = Uri.splitQueryString(
    suffix.substring(queryStart + 1, queryEnd),
  ).entries.where((e) => !_listStateParams.contains(e.key));
  final fragment = fragmentStart == -1 ? '' : suffix.substring(fragmentStart);
  if (kept.isEmpty) return fragment;
  final query = kept.map(
    (e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
  ).join('&');
  return '?$query$fragment';
}

/// Index of the query/fragment separator, or the length when there is none.
int _suffixBoundary(String url) {
  final query = url.indexOf('?');
  final fragment = url.indexOf('#');
  if (query == -1 && fragment == -1) return url.length;
  if (fragment == -1) return query;
  if (query == -1) return fragment;
  return query < fragment ? query : fragment;
}

/// Whether a report of [location] would write the canonical path the engine
/// already shows. Reporting is what pushes/replaces a history entry; a report
/// whose canonical form equals the engine URL only overwrites the entry the
/// app is already on, which is what breaks browser forward. Suppressed.
bool canonicalReportIsEngineUrl(String location, String enginePath) {
  // getPath() is pathname + search; the report location may carry a
  // scheme/host. Compare paths only, and treat a trailing slash as the same
  // location: a mismatch here pushes a duplicate entry for the current page.
  final engine = Uri.parse(enginePath).path;
  var canonical = canonicalWebPath(Uri.parse(location).path);
  if (canonical.length > 1 && canonical.endsWith('/')) {
    canonical = canonical.substring(0, canonical.length - 1);
  }
  final base = engine.length > 1 && engine.endsWith('/')
      ? engine.substring(0, engine.length - 1)
      : engine;
  return canonical == base;
}
