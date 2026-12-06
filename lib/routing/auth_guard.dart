/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:flutter/foundation.dart';

class AuthGuard extends AutoRouteGuard {
  final AuthRepository _authRepository;
  final bool isWeb;

  AuthGuard({required this._authRepository, this.isWeb = kIsWeb});

  @override
  void onNavigation(NavigationResolver resolver, StackRouter router) {
    if (resolver.routeName == DebugRoute.name ||
        resolver.routeName == LogsRoute.name ||
        resolver.routeName == LogDetailsRoute.name ||
        resolver.routeName == ChooseLogSessionRoute.name ||
        resolver.routeName == UpdatesRoute.name) {
      resolver.next(true);
      return;
    }
    if (resolver.routeName == ConnectServerRoute.name) {
      // ConnectServer is how a server is added, so it must be reachable both
      // on a fresh install and once servers exist; bouncing it back when one
      // is registered made "Add server" do nothing.
      //
      // One exception: a guard re-evaluation that fires while a connect is in
      // flight must not strand the user here. addServer registers the server
      // and notifies listeners before connect returns, so the router's
      // re-evaluation visits ConnectServer with a server now registered and
      // the user not yet signed in. The connect flow navigates to Login on
      // success, but a stale re-evaluation re-pushes ConnectServer on top of
      // that stack (the web picker-Connect dead end, BUG-1): the page stays on
      // "Connect Server" while the address is already /auth/login. With a
      // server registered and no session yet, the next step is Login, so
      // redirect there instead of keeping ConnectServer.
      if (resolver.isReevaluating &&
          _authRepository.hasServer &&
          !_authRepository.isAuthenticated) {
        resolver.next(false);
        router.replaceAll([const LoginRoute()]);
        return;
      }
      resolver.next(true);
      return;
    }
    if (!_authRepository.hasServer) {
      if (isWeb) {
        // Web has no local library, so without a registered server the user
        // must connect one rather than landing on an empty MainRoute.
        resolver.next(false);
        router.replaceAll([const ConnectServerRoute()]);
        return;
      }
      // local-source rule: with no real server registered, everything renders
      // from the local library index without a login. ConnectServer stays
      // reachable (it is how a server is added); Login is bounced to home.
      if (resolver.routeName == LoginRoute.name) {
        resolver.next(false);
        router.replaceAll([const MainRoute()]);
        return;
      }
      resolver.next(true);
      return;
    }

    final isLocalActive =
        !isWeb &&
        _authRepository.activeServerId == AuthRepository.localServerId;
    if (isLocalActive) {
      if (resolver.routeName == LoginRoute.name) {
        resolver.next(false);
        router.replaceAll([const MainRoute()]);
        return;
      }
      resolver.next(true);
      return;
    }

    if (resolver.routeName == LoginRoute.name &&
        _authRepository.isAuthenticated) {
      resolver.next(false);
      router.replaceAll([const MainRoute()]);
      return;
    }

    if (resolver.routeName != LoginRoute.name &&
        !_authRepository.isAuthenticated) {
      // Merged home: the home renders every source, so an unauthenticated
      // active server does not mean there is nothing to browse — the local
      // library (native) and any other authenticated server still render.
      // The user is not bounced to a login page for a source they are not
      // signing into right now. Web has no local source: with no
      // authenticated server at all the login page is the only way in.
      if (!isWeb || _authRepository.hasAuthenticatedServer) {
        resolver.next(true);
        return;
      }
      resolver.next(false);
      router.replaceAll([const LoginRoute()]);
      return;
    }

    resolver.next(true);
  }
}
