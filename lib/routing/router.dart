/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/routing/auth_guard.dart';
import 'package:crossonic/routing/main_toplevel_guard.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/system_integration.dart';
import 'package:crossonic/utils/web_url_strategy.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

@AutoRouterConfig(replaceInRouteName: 'Screen|Page,Route')
class AppRouter extends RootStackRouter {
  final AuthRepository _authRepository;

  /// The address the web page was opened with, if the build can read one.
  ///
  /// Web builds serve hash URLs, so the platform deep link a page opened on
  /// carries only the fragment: a path-shaped share link never reaches
  /// [deepLink]'s platform link. The address itself is resolved once, when
  /// the initial link is handled. Injected (rather than reading [Uri.base]
  /// directly) so tests can drive the web entry point; null on native
  /// platforms.
  final Uri? Function()? browserLocation;

  /// The engine address (pathname + search), injected like [browserLocation]
  /// so the report-suppression rule is testable off web.
  final String? Function()? browserPath;

  /// Whether the app runs on the web. Injected (default [kIsWeb]) so the
  /// auth guard and the share-link browse rule are testable off web: the
  /// local library is a native-only source, so web without any authenticated
  /// server has nothing to browse and must sign in.
  final bool isWeb;

  AppRouter({
    required this._authRepository,
    this.browserLocation,
    this.browserPath,
    this.isWeb = kIsWeb,
  });

  @override
  // TODO: implement defaultRouteType
  RouteType get defaultRouteType => const RouteType.material(
    // disables custom predictive back transition and uses configured default value
    enablePredictiveBackGesture: false,
  );

  @override
  List<AutoRouteGuard> get guards => [
    AuthGuard(authRepository: _authRepository, isWeb: isWeb),
  ];

  AutoRouterDelegate? _canonicalDelegate;

  /// Builds the delegate once, mirroring the base lazy cache, but returns the
  /// canonical-URL subclass so a tabless share URL the tree does not match
  /// is routed through [shareLinkDeepLink] instead of being dropped.
  @override
  AutoRouterDelegate delegate({
    String? navRestorationScopeId,
    WidgetBuilder? placeholder,
    NavigatorObserversBuilder navigatorObservers =
        AutoRouterDelegate.defaultNavigatorObserversBuilder,
    DeepLinkBuilder? deepLinkBuilder,
    bool rebuildStackOnDeepLink = false,
    Listenable? reevaluateListenable,
    Clip clipBehavior = Clip.hardEdge,
  }) {
    return _canonicalDelegate ??= _CanonicalUrlDelegate(
      this,
      navRestorationScopeId: navRestorationScopeId,
      navigatorObservers: navigatorObservers,
      placeholder: placeholder,
      rebuildStackOnDeepLink: rebuildStackOnDeepLink,
      deepLinkBuilder: deepLinkBuilder,
      reevaluateListenable: reevaluateListenable,
      clipBehavior: clipBehavior,
      onUnmatched: shareLinkDeepLink,
      enginePath: () => (browserPath ?? currentBrowserPath)(),
    );
  }

  /// Suppresses a report only when its canonical form is the engine URL AND
  /// the previous accepted report mapped to that same engine path: that entry
  /// is the one the app wrote, so it carries the serialCount a pop to it is
  /// recognisable by, and re-reporting it only overwrites the entry the app
  /// is on, which is what breaks browser forward. A report of any other
  /// location must run: it is what writes the serialCount of its entry, and
  /// a pop to an entry without one is ignored, which breaks browser back.
  /// The first report passes: there is no previous accepted report.
  bool _neglectCanonicalReport(String? location) {
    if (location == null) return false;
    final engine = (browserPath ?? currentBrowserPath)();
    if (engine == null) {
      _lastReportedLocation = location;
      return false;
    }
    // At boot the app first reports its root shell '/'; when the page opened
    // on a deep link, that report is the app's pre-deep-link state and must
    // not push — the deep link is the initial route and will write the opened
    // entry itself.
    final suppressed =
        (_lastReportedLocation == null &&
            canonicalReportIsEngineUrl(location, '/') &&
            !canonicalReportIsEngineUrl(engine, '/')) ||
        (canonicalReportIsEngineUrl(location, engine) &&
            _lastReportedLocation != null &&
            canonicalReportIsEngineUrl(_lastReportedLocation!, engine));
    if (!suppressed) _lastReportedLocation = location;
    return suppressed;
  }

  String? _lastReportedLocation;

  @override
  RouterConfig<UrlState> config({
    DeepLinkTransformer? deepLinkTransformer,
    DeepLinkBuilder? deepLinkBuilder,
    String? navRestorationScopeId,
    WidgetBuilder? placeholder,
    NavigatorObserversBuilder navigatorObservers =
        AutoRouterDelegate.defaultNavigatorObserversBuilder,
    bool includePrefixMatches = !kIsWeb,
    bool Function(String? location)? neglectWhen,
    bool rebuildStackOnDeepLink = false,
    Listenable? reevaluateListenable,
    Clip clipBehavior = Clip.hardEdge,
  }) {
    return super.config(
      deepLinkTransformer: deepLinkTransformer,
      deepLinkBuilder: deepLinkBuilder,
      navRestorationScopeId: navRestorationScopeId,
      placeholder: placeholder,
      navigatorObservers: navigatorObservers,
      includePrefixMatches: includePrefixMatches,
      // compose: the caller's rule stays in force, the canonical report rule
      // is added on top
      neglectWhen: (location) =>
          _neglectCanonicalReport(location) ||
          (neglectWhen?.call(location) ?? false),
      rebuildStackOnDeepLink: rebuildStackOnDeepLink,
      reevaluateListenable: reevaluateListenable,
      clipBehavior: clipBehavior,
    );
  }

  final List<AutoRoute> _childRoutes = [
    AutoRoute(
      path: "release/:id",
      page: AlbumRoute.page,
      title: (context, data) => "Release",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "artist/:id",
      page: ArtistRoute.page,
      title: (context, data) => "Artist",
      restorationId: (match) => match.fullPath,
    ),
    // the literal playlist addresses come before playlist/:id: the matcher
    // takes the first route whose path matches, so a param route declared
    // first swallows 'create' as a playlist id and the form never opens
    AutoRoute(
      path: "playlist/create",
      page: CreatePlaylistRoute.page,
      title: (context, data) => "Create Playlist",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "playlist/update/:id",
      page: UpdatePlaylistRoute.page,
      title: (context, data) => "Update Playlist",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "playlist/:id",
      page: PlaylistRoute.page,
      title: (context, data) => "Playlist",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "song/:id",
      page: SongRoute.page,
      title: (context, data) => "Song",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "artists",
      page: ArtistsRoute.page,
      title: (context, data) => "Artists",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "releases",
      page: AlbumsRoute.page,
      title: (context, data) => "Releases",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "songs",
      page: SongsRoute.page,
      title: (context, data) => "Songs",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "genres",
      page: GenresRoute.page,
      title: (context, data) => "Genres",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "years",
      page: YearsRoute.page,
      title: (context, data) => "Years",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "bpm",
      page: BpmRoute.page,
      title: (context, data) => "BPM",
      restorationId: (match) => match.fullPath,
    ),
  ];

  @override
  List<AutoRoute> get routes => [
    AutoRoute(
      initial: true,
      path: "/",
      page: MainRoute.page,
      guards: [const MainTopLevelGuard()],
      children: [
        AutoRoute(
          path: "home",
          page: const EmptyShellRoute("HomeTab"),
          title: (context, data) => "",
          children: [
            AutoRoute(
              page: HomeRoute.page,
              path: "",
              title: (context, data) => "Home",
            ),
            ..._childRoutes,
          ],
          restorationId: (match) => match.fullPath,
        ),
        AutoRoute(
          path: "browse",
          page: const EmptyShellRoute("BrowseTab"),
          title: (context, data) => "",
          children: [
            AutoRoute(
              page: BrowseRoute.page,
              path: "",
              title: (context, data) => "Browse",
            ),
            ..._childRoutes,
          ],
          restorationId: (match) => match.fullPath,
        ),
        AutoRoute(
          path: "playlists",
          page: const EmptyShellRoute("PlaylistTab"),
          title: (context, data) => "",
          children: [
            AutoRoute(
              page: PlaylistsRoute.page,
              path: "",
              title: (context, data) => "Playlists",
            ),
            ..._childRoutes,
          ],
          restorationId: (match) => match.fullPath,
        ),
      ],
    ),
    AutoRoute(
      path: "/auth/connect",
      page: ConnectServerRoute.page,
      title: (context, data) => "Connect Server",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/auth/login",
      page: LoginRoute.page,
      title: (context, data) => "Login",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/queue",
      page: QueueRoute.page,
      title: (context, data) => "Queue",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/queue/select",
      page: SelectQueueRoute.page,
      title: (context, data) => "Select Queue",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings",
      page: SettingsRoute.page,
      title: (context, data) => "Settings",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/servers",
      page: ServersRoute.page,
      title: (context, data) => "Servers",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/musicFolders",
      page: MusicFoldersRoute.page,
      title: (context, data) => "Music Folders",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/homeLayout",
      page: HomeLayoutRoute.page,
      title: (context, data) => "Home Layout",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/appearance",
      page: AppearanceRoute.page,
      title: (context, data) => "Appearance",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/transcoding",
      page: TranscodingRoute.page,
      title: (context, data) => "Transcoding",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/sync",
      page: SyncRoute.page,
      title: (context, data) => "Local Synchronization",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/replayGain",
      page: ReplayGainRoute.page,
      title: (context, data) => "Replay Gain",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/prefetch",
      page: PrefetchRoute.page,
      title: (context, data) => "Queue Prefetching",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/scan",
      page: ScanRoute.page,
      title: (context, data) => "Scan",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/debug",
      page: DebugRoute.page,
      title: (context, data) => "Debug",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/debug/logs",
      page: LogsRoute.page,
      title: (context, data) => "Logs",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/debug/logs/chooseSession",
      page: ChooseLogSessionRoute.page,
      title: (context, data) => "Choose Session",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/settings/debug/logs/details",
      page: LogDetailsRoute.page,
      title: (context, data) => "Message Details",
      restorationId: (match) => match.fullPath,
    ),
    if (!systemIntegrationConfig.versionCheckExternallyDisabled) ...[
      AutoRoute(
        path: "/settings/updates",
        page: UpdatesRoute.page,
        title: (context, data) => "Updates",
        restorationId: (match) => match.fullPath,
      ),
    ],
    AutoRoute(
      path: "/lyrics",
      page: LyricsRoute.page,
      title: (context, data) => "Lyrics",
      restorationId: (match) => match.fullPath,
    ),
    AutoRoute(
      path: "/cast",
      page: CastingRoute.page,
      title: (context, data) => "Casting",
      restorationId: (match) => match.fullPath,
    ),
  ];

  /// Share-link tree to apply after a login completes. Saved when a share
  /// link arrives while the auth guard redirects to the login page; the
  /// login success handler applies it via [takePendingShareLink].
  List<PageRouteInfo>? _pendingShareLink;

  List<PageRouteInfo>? takePendingShareLink() {
    final pending = _pendingShareLink;
    _pendingShareLink = null;
    return pending;
  }

  /// Deep-link builder for platform links (web URLs, Android intents).
  ///
  /// Share links point at app routes without a tab prefix, so they don't
  /// match the router tree — the detail routes are tab children, reachable
  /// only under the home/browse/playlists prefixes. Matching them under the
  /// home tab makes them resolve, and [rootedTabRoutes] keeps the tab's
  /// root route in the stack, exactly as a tab-prefixed URL does. Links
  /// that match no route are ignored: the app opens home.
  ///
  /// On web a canonical share URL the tree does not match arrives with no
  /// segments (the matcher discards partial matches) and is routed by
  /// [_CanonicalUrlDelegate]; this branch resolves the links that reach the
  /// builder with nothing matched, i.e. the native app_links entry. The
  /// builder's result IS the initial route, which is
  /// the only place the opened address can take effect: a navigation started
  /// after the first frame (e.g. in a post-frame callback) is replaced when
  /// the router handles its own initial route.
  DeepLink deepLink(PlatformDeepLink link) {
    final location = link.initial ? browserLocation?.call() : null;
    // a URL copied from the pre-canonical (hash) release carries its target in
    // the fragment; resolve it before the path, which is '/' for such a URL
    if (location != null && location.fragment.startsWith('/')) {
      final legacy = resolveShareLink(location.fragment);
      if (legacy != null) return DeepLink(legacy);
      if (matcher.match(location.fragment) != null) {
        return DeepLink.path(location.fragment, includePrefixMatches: false);
      }
    }
    final fromLocation = location == null
        ? null
        : resolveShareLink(location.path);
    if (fromLocation != null) return DeepLink(fromLocation);
    // a canonical tab URL opened in the browser is an internal tree path
    // reported without the tab prefix; the prefix-less parse resolves it
    if (location != null && matcher.match(location.path) != null) {
      return DeepLink.path(location.path, includePrefixMatches: false);
    }
    // a link the tree cannot match at all is a share URL (or a malformed
    // one); resolving it keeps the app on home when it is not a share target
    if (link.matches.isEmpty) {
      final routes = resolveShareLink(link.path);
      if (routes == null) {
        // a canonical tab URL is an internal tree path reported without the
        // tab prefix, so the prefix-less parse resolves it; a path the tree
        // cannot match at all is not a target and opens home
        if (matcher.match(link.path) != null) {
          return DeepLink.path(link.path, includePrefixMatches: false);
        }
        return const DeepLink.path('/');
      }
      return DeepLink(routes);
    }
    return DeepLink(rootedTabRoutes(link.matches));
  }

  /// Whether the user can browse without signing in first, mirroring the
  /// auth guard: native always has the local library as a source, web needs
  /// at least one authenticated server. When false, a share link is recorded
  /// for after login instead of navigating (the guard shows login).
  bool get _canBrowse =>
      _authRepository.isAuthenticated ||
      _authRepository.hasAuthenticatedServer ||
      !isWeb;

  /// Routes for a share link, recording the target for after login when the
  /// user is not authenticated (the guard replaces the stack with login).
  List<PageRouteInfo>? resolveShareLink(String path) {
    final routes = shareLinkRoutes(path);
    if (routes != null && !_canBrowse) {
      _pendingShareLink = routes;
    }
    return routes;
  }

  /// Navigates a share link that arrives while the app is running (Android
  /// intent via app_links). Malformed links open home, as in the builder.
  void shareLinkDeepLink(Uri uri) {
    final routes = resolveShareLink(uri.path);
    if (!_canBrowse) {
      // the guard is already showing login/connect-server and
      // resolveShareLink has recorded the target for after login;
      // navigating would rebuild the auth page and drop typed credentials
      return;
    }
    if (routes == null) {
      // a canonical tab URL is an internal path (the URL strategy only
      // strips the tab prefix on report), so the tree matches it prefix-less;
      // a path the tree cannot match at all is not a link target and opens
      // home, as the spec requires
      final matches = matcher.match(uri.path);
      if (matches != null) {
        navigateAll(matches);
        return;
      }
      navigateAll(matcher.match('/home')!);
      return;
    }
    navigateAll(routes.map((r) => matcher.matchByRoute(r)!).toList());
  }

  /// Route infos for a tabless share URL, tab-rooted, null if it is not a
  /// share target.
  List<PageRouteInfo>? shareLinkRoutes(String path) {
    final tabPath = shareLinkTabPath(path);
    if (tabPath == null) {
      // canonical tabless tab-child addresses are internal tree paths
      // reported without the tab prefix; a generic prefix-less match cannot
      // resolve them (playlist/:id shadows playlist/create, and an unknown
      // tail is absorbed by the tab root), so the whitelist of tab children
      // builds the tab-rooted stack directly, as the song branch does.
      // Anything not in the whitelist is not a tab-child address and keeps
      // resolving through the existing branches.
      final uri = Uri.parse(path);
      final segments = uri.path.split('/').where((s) => s.isNotEmpty).toList();
      final leafName = switch (segments) {
        ['releases'] => AlbumsRoute.name,
        ['artists'] => ArtistsRoute.name,
        ['songs'] => SongsRoute.name,
        ['genres'] => GenresRoute.name,
        ['years'] => YearsRoute.name,
        ['bpm'] => BpmRoute.name,
        ['playlist', 'create'] => CreatePlaylistRoute.name,
        ['playlist', 'update', String _] => UpdatePlaylistRoute.name,
        _ => null,
      };
      if (leafName == null) return null;
      final leafParams = segments.length == 3 && segments[1] == 'update'
          ? {'id': Uri.decodeComponent(segments[2])}
          : const <String, dynamic>{};
      return [
        PageRouteInfo(
          MainRoute.name,
          initialChildren: [
            PageRouteInfo(
              'HomeTab',
              initialChildren: [
                const PageRouteInfo(HomeRoute.name),
                PageRouteInfo(
                  leafName,
                  rawPathParams: leafParams,
                  rawQueryParams: uri.queryParameters,
                ),
              ],
            ),
          ],
        ),
      ];
    }
    final segments = Uri.parse(path).path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.first == 'song') {
      // Navidrome song ids contain a '/' encoded as %2F; the path matcher
      // decodes it into two segments and can't capture it in one :id, so
      // the route is built directly from the once-decoded segment
      return [
        PageRouteInfo(
          MainRoute.name,
          initialChildren: [
            PageRouteInfo(
              "HomeTab",
              initialChildren: [
                const PageRouteInfo(HomeRoute.name),
                PageRouteInfo(
                  SongRoute.name,
                  rawPathParams: {'id': Uri.decodeComponent(segments[1])},
                ),
              ],
            ),
          ],
        ),
      ];
    }
    final matches = matcher.match(tabPath);
    return matches == null ? null : rootedTabRoutes(matches);
  }
}

/// Tab shell route name -> name of the route that roots the shell's stack.
const Map<String, String> _tabRootRouteNames = {
  "HomeTab": HomeRoute.name,
  "BrowseTab": BrowseRoute.name,
  "PlaylistTab": PlaylistsRoute.name,
};

/// Maps a tabless share URL path to the home-tab router path.
///
/// Share links are /release, /artist, /song, /playlist with an opaque id; the
/// matching routes are tab children, so the path is prefixed with the home
/// tab. Anything else — extra segments, empty id, playlist/create,
/// playlist/update — is not a share target and returns null. Song ids stay
/// percent-encoded; the matcher decodes them once, so an encoded id stays a
/// single segment.
///
/// The id may be server-scoped (`<serverUuid>:<rawId>`, the form the app
/// writes into the address bar). The segments are rejoined with a plain
/// `join('/')`, never `package:path`'s join: on web the path package runs in
/// url style, where a `:`-bearing segment reads as a scheme-bearing URL and
/// join() drops every segment before it — `/release/<uuid>:<id>` would lose
/// `release`, match no detail route, and reload to home.
String? shareLinkTabPath(String path) {
  // split the raw (encoded) path: %2F inside an id stays inside the segment
  final segments = Uri.parse(path).path
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList();
  if (segments.length != 2) return null;
  final id = segments[1];
  return switch (segments.first) {
    "release" ||
    "artist" ||
    "song" when id.isNotEmpty => "/home/${segments.join('/')}",
    // playlist ids are opaque: numeric on crossonic-server, alphanumeric on
    // Navidrome. playlist/create and playlist/update/:id are internal routes,
    // not share targets, so those two literals stay excluded.
    "playlist" when id != "create" && id != "update" =>
      "/home/${segments.join('/')}",
    _ => null,
  };
}

/// Returns [matches] as route infos with tab shells rooted at their root
/// route (e.g. HomeTab[HomeRoute, ArtistRoute] instead of HomeTab[ArtistRoute]).
List<PageRouteInfo> rootedTabRoutes(List<RouteMatch> matches) {
  return matches.map(_rootedTabMatch).toList();
}

PageRouteInfo _rootedTabMatch(RouteMatch match) {
  final rootName = _tabRootRouteNames[match.name];
  var children = match.children?.map(_rootedTabMatch).toList();
  if (rootName != null &&
      children != null &&
      children.isNotEmpty &&
      children.first.routeName != rootName) {
    children = [PageRouteInfo(rootName), ...children];
  }
  return PageRouteInfo(
    match.name,
    rawPathParams: match.params.rawMap,
    rawQueryParams: match.queryParams.rawMap,
    fragment: match.fragment,
    redirectedFrom: match.redirectedFrom,
    stringMatch: match.stringMatch,
    args: match.args,
    initialChildren: children,
  );
}

/// Delegate for canonical web URLs: the route tree does not match a
/// tabless share URL, so the platform reports it with no segments and the
/// base delegate ignores it. The app's share-link entry point resolves it.
class _CanonicalUrlDelegate extends AutoRouterDelegate {
  _CanonicalUrlDelegate(
    super.controller, {
    super.placeholder,
    super.navRestorationScopeId,
    super.navigatorObservers,
    super.deepLinkBuilder,
    super.rebuildStackOnDeepLink,
    super.reevaluateListenable,
    super.clipBehavior,
    required this.onUnmatched,
    required this.enginePath,
  });

  final void Function(Uri) onUnmatched;
  final String? Function() enginePath;

  @override
  UrlState? get currentConfiguration {
    // a platform pop (or a boot on a deep link) lands on an entry the app did
    // not write; the report that writes its serialCount must REPLACE it, so the
    // forward stack the browser popped back from survives. The signal is the
    // url state the app is reporting, in canonical form, equal to the engine
    // path the app is now on: that entry is the one the app is on, so writing
    // its serialCount overwrites it, never appends a new entry. The base
    // delegate builds the url state directly from the configuration, so the
    // replace flag is added here, where the report is restored.
    final state = urlState;
    final engine = enginePath();
    if (engine != null &&
        canonicalReportIsEngineUrl(state.uri.toString(), engine)) {
      return state.copyWith(shouldReplace: true);
    }
    return state;
  }

  @override
  Future<void> setNewRoutePath(UrlState configuration) async {
    if (configuration.uri.path == '/') {
      // the app root is the boot entry: the parser matches the root shell for
      // '/', so the base delegate's LCA keeps the tab stack where it is and the
      // app re-reports its own page; report the home tab path instead, which
      // sets the url state to /home, moves the stack to the home root, and
      // reports '/' for the entry the engine popped to. The check is the uri
      // path: the pop arrives with the root shell segment and, in the test
      // binding, with none.
      controller.navigateAll(controller.matcher.match('/home')!);
      notifyListeners();
      return SynchronousFuture(null);
    }
    if (!configuration.hasSegments) {
      // the early return is deliberate: super.setNewRoutePath parses the
      // canonical URL against the tree, finds nothing, and builds the initial
      // route (home); the share resolver does the routing
      onUnmatched(configuration.uri);
      return;
    }
    return super.setNewRoutePath(configuration);
  }
}
