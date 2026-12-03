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
      resolver.next(false);
      router.replaceAll([const LoginRoute()]);
      return;
    }

    resolver.next(true);
  }
}
