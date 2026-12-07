/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:crossonic/app_shortcuts.dart';
import 'package:crossonic/config/boot_report.dart';
import 'package:crossonic/config/providers.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/logger/log_repository.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:crossonic/routing/router.dart';
import 'package:crossonic/ui/common/boot_screens.dart';
import 'package:crossonic/ui/main/main_app.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

/// Builds the startup providers and renders the app behind them.
///
/// `runApp` must not wait for startup: when the first frame depended on
/// `createProviders` finishing, a hung or failing startup step left the
/// screen black forever (the beta+46 Pixel report). Instead this widget
/// renders immediately — a "Starting up" screen that always carries text
/// — and swaps in the real app as soon as the providers are ready. A
/// stage that throws or exceeds its timeout is recorded in the
/// [BootReport] and skipped, so one broken step degrades its feature
/// instead of blocking the frame.
class Bootstrapper extends StatefulWidget {
  final MethodChannelService methodChannelService;
  final LogRepository logRepository;

  /// The address the web page was opened with (see
  /// [AppRouter.browserLocation]); null on native platforms.
  final Uri? Function()? browserLocation;

  /// Test seam: builds the provider list. Defaults to [createProviders].
  /// The signature mirrors [createProviders] exactly (named parameters), so
  /// any drift between seam and real factory is a compile error, not a
  /// runtime NoSuchMethodError on the default wiring.
  @visibleForTesting
  final Future<List<SingleChildWidget>> Function({
    required MethodChannelService methodChannelService,
    required LogRepository logRepository,
    BootReport? bootReport,
  })?
  providerFactory;

  /// Test seam: builds the app tree from the providers. Defaults to the
  /// real router + [MainApp] tree.
  @visibleForTesting
  final Widget Function(
    BuildContext context,
    List<SingleChildWidget> providers,
  )?
  appBuilder;

  const Bootstrapper({
    super.key,
    required this.methodChannelService,
    required this.logRepository,
    this.browserLocation,
    this.providerFactory,
    this.appBuilder,
  });

  @override
  State<Bootstrapper> createState() => _BootstrapperState();
}

class _BootstrapperState extends State<Bootstrapper> {
  final BootReport _boot = BootReport.instance;
  List<SingleChildWidget>? _providers;
  Timer? _firstFrameWatchdog;
  bool _slowBoot = false;

  @override
  void initState() {
    super.initState();
    _start();
    // First-frame watchdog: if the real app has not rendered a frame
    // within 15 s, stop waiting silently and escalate the startup screen
    // to the full stage report. The stages themselves carry their own
    // timeouts (see [BootReport.run]); this is the outer bound.
    _firstFrameWatchdog = Timer(BootReport.firstFrameTimeout, () {
      if (!mounted || _providers != null) return;
      Log.warn(
        "startup has not finished within "
        "${BootReport.firstFrameTimeout.inSeconds}s — showing the stage "
        "report",
      );
      setState(() => _slowBoot = true);
    });
  }

  Future<void> _start() async {
    try {
      final factory = widget.providerFactory ?? createProviders;
      final providers = await factory(
        methodChannelService: widget.methodChannelService,
        logRepository: widget.logRepository,
        bootReport: _boot,
      );
      // One line that makes a field startup report readable: every stage
      // with its final state and duration, so "which stage was slow or
      // missing" no longer needs a debug build to answer (the +53 phone
      // report could see the migration start and the timeouts, but not
      // what completed).
      Log.info("startup complete: ${_boot.describeOneLine()}");
      if (!mounted) return;
      setState(() => _providers = providers);
    } catch (e, st) {
      // createProviders guards its stages; an error reaching here means
      // the wiring itself failed (a repository constructor, for example).
      // Show the error text instead of a black screen.
      _boot.setFatalError(e, st);
      if (!mounted) return;
      setState(() {});
    }
  }

  @override
  void dispose() {
    _firstFrameWatchdog?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_boot.hasFatalError) {
      return BootErrorScreen(
        error: _boot.fatalError!,
        stackTrace: _boot.fatalStackTrace,
        boot: _boot,
      );
    }
    final providers = _providers;
    if (providers == null) {
      return StartupScreen(boot: _boot, slowBoot: _slowBoot);
    }
    // The first frame of the real app is built: the watchdog no longer
    // needs to escalate.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _boot.markFirstFrameBuilt(),
    );
    final appBuilder = widget.appBuilder;
    if (appBuilder != null) {
      // MultiProvider asserts on an empty list — and in release an empty
      // Nested renders nothing at all, a textless frame. The test seam
      // may hand us an empty provider list; render the app tree directly
      // then instead of building a black screen.
      if (providers.isEmpty) return appBuilder(context, providers);
      return MultiProvider(
        providers: providers,
        child: appBuilder(context, providers),
      );
    }
    // The real tree reads its repositories from the context (AuthRepository,
    // ThemeManager, ...): the factory's provider list must be installed above
    // it, exactly like the pre-bootstrapper main.dart wrapped this subtree.
    // Dropping the list here cost the beta+47 proof a "Provider<AuthRepository>
    // not found" error screen on every launch.
    return MultiProvider(
      providers: providers,
      child: AppShortcuts(
        child: Builder(
          builder: (context) {
            final router = AppRouter(
              authRepository: context.read(),
              browserLocation: widget.browserLocation,
            );
            final routerConfig = router.config(
              reevaluateListenable: context.read<AuthRepository>(),
              deepLinkBuilder: router.deepLink,
            );
            registerShareLinkListener(router);
            return MainApp(routerConfig: routerConfig);
          },
        ),
      ),
    );
  }
}

StreamSubscription<Uri>? _shareLinkSubscription;

/// Share links on Android arrive as intents; app_links exposes them as a
/// stream. Flutter reports '/' as the initial route on Android, so the
/// launch link never reaches the router: app_links emits it when the
/// stream is subscribed, which makes this the only consumer of a
/// cold-start link.
void registerShareLinkListener(AppRouter router) {
  if (kIsWeb || !Platform.isAndroid) return;
  if (_shareLinkSubscription != null) return;
  _shareLinkSubscription = listenShareLinks(
    AppLinks().uriLinkStream,
    router.shareLinkDeepLink,
  );
}

/// Subscribes to share links and passes every link to [onLink], including
/// the launch link app_links emits at subscription time.
StreamSubscription<Uri> listenShareLinks(
  Stream<Uri> stream,
  void Function(Uri) onLink,
) {
  return stream.listen(onLink);
}