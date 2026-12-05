/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:audio_service_mpris/mpris.dart';
import 'package:crossonic/config/boot_report.dart';
import 'package:crossonic/config/bootstrapper.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/logger/log_repository.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:crossonic/ui/common/boot_screens.dart';
import 'package:crossonic/utils/exit.dart';
import 'package:crossonic/utils/global_errors.dart';
import 'package:crossonic/utils/pointer_position.dart';
import 'package:crossonic/utils/web_url_strategy.dart';
import 'package:crossonic/window_listener.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_single_instance/flutter_single_instance.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

// The share-link helper moved to the bootstrapper (it registers the
// listener where the router is built); re-exported so existing callers
// and tests keep importing it from main.
export 'package:crossonic/config/bootstrapper.dart' show listenShareLinks;

final defaultLightColorScheme = ColorScheme.fromSeed(
  seedColor: Colors.blue,
  brightness: Brightness.light,
);
final defaultDarkColorScheme = ColorScheme.fromSeed(
  seedColor: Colors.blue,
  brightness: Brightness.dark,
);

void main() {
  runZonedGuarded(() async {
    await _main();
  }, (error, stack) {
    // Root-zone catch-all: an async error that escaped the widget tree,
    // or a startup step that threw before runApp. It is logged to the
    // persisted log and collected for the global error surface; if the
    // app has not started yet, the error is rendered instead of leaving
    // a black screen.
    Log.error("uncaught asynchronous error", e: error, st: stack);
    GlobalErrors.instance.record(error, stack);
    if (!_appStarted) {
      _appStarted = true;
      final boot = BootReport.instance;
      boot.setFatalError(error, stack);
      runApp(BootErrorScreen(error: error, stackTrace: stack, boot: boot));
    }
  });
}

bool _appStarted = false;

Future<void> _main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSizeBytes = 200 << 20; // 200 MB

  MethodChannelService methodChannelService = MethodChannelService();

  LogRepository logRepository = LogRepository();

  Log.init(logRepository, methodChannelService);

  // Build errors render as a scrollable, selectable error box in release
  // too, never as a silent screen.
  ErrorWidget.builder = bootErrorBox;

  LicenseRegistry.addLicense(() async* {
    final license = await rootBundle.loadString(
      "assets/fonts/Roboto_LICENSE.txt",
    );
    yield LicenseEntryWithLineBreaks(["Roboto"], license);
  });
  if (!kIsWeb && (Platform.isIOS || Platform.isMacOS || Platform.isWindows)) {
    LicenseRegistry.addLicense(_mediaLibraryLicenses);
  } else if (!kIsWeb && AppImageRepository.isAppImage) {
    LicenseRegistry.addLicense(_appImageMediaLibraryLicenses);
  }

  Log.info(
    "App started. Engine ID: ${PlatformDispatcher.instance.engineId}, Configuration: ${kDebugMode
        ? "debug"
        : kProfileMode
        ? "profile"
        : "release"}",
  );

  if (kIsWasm) {
    Log.info("Running on WebAssembly");
  } else if (kIsWeb) {
    Log.info("Running on JavaScript");
  }

  FlutterSingleInstance.onFocus = (metadata) async {
    try {
      Version version = Version.fromJson(metadata);
      final currentVersion = await VersionRepository.getCurrentVersion();
      if (currentVersion != version) {
        Log.info(
          "An instance with a different version is trying to start, exiting...",
        );
        await exitApp();
      }
    } catch (_) {}

    if (!(await windowManager.isVisible())) {
      await windowManager.show();
    }
  };

  if (!(await FlutterSingleInstance().isFirstInstance())) {
    Log.info("App is already running. Trying to focus running instance...");
    final err = await FlutterSingleInstance().focus(
      await VersionRepository.getCurrentVersion(),
    );
    if (err == null) {
      exit(0);
    } else {
      Log.warn("Failed to focus running instance");
    }
  }

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
    await windowManager.ensureInitialized();
    WindowOptions windowOptions = const WindowOptions(
      size: Size(1300, 850),
      center: true,
      title: "Crossonic",
    );
    CrossonicWindowListener.enable();
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
    });
    if (Platform.isLinux) {
      OrgMprisMediaPlayer2.onRaise = () => windowManager.show();
    }
  }

  if (!kIsWeb && kReleaseMode && Platform.isAndroid) {
    try {
      await FlutterDisplayMode.setHighRefreshRate();
      Log.debug("Enabled high refresh rate");
    } catch (e, st) {
      Log.warn("Failed to enable high refresh rate", e: e, st: st);
    }
  }

  Uri? rawLocation;
  if (kIsWeb) {
    // capture the opened address before the strategy strips the hash: a
    // legacy hash share URL carries its target in the fragment, and the
    // deep-link builder can only resolve it from the raw location
    rawLocation = initialBrowserLocation();
    // hash URLs and the tab prefix must never reach the address bar: the
    // browser shows one canonical path per location, so the strategy
    // canonicalizes every URL the router writes (see web_url_strategy.dart)
    setUrlStrategy(CanonicalPathUrlStrategy());
  }

  // The first frame must not depend on startup finishing: the bootstrapper
  // renders immediately and swaps in the app once the providers are ready
  // (a hung or failing startup step used to leave a black screen forever).
  _appStarted = true;
  runApp(
    PointerPositionListener(
      child: Bootstrapper(
        methodChannelService: methodChannelService,
        logRepository: logRepository,
        browserLocation: kIsWeb ? () => rawLocation : null,
      ),
    ),
  );
}

Stream<LicenseEntry> _mediaLibraryLicenses() async* {
  final lgpl3 = await rootBundle.loadString("assets/licenses/LGPL-3.0.txt");
  final gpl3 = await rootBundle.loadString("assets/licenses/GPL-3.0.txt");
  final lgpl21 = await rootBundle.loadString("assets/licenses/LGPL-2.1.txt");
  final apache2 = await rootBundle.loadString("assets/licenses/Apache-2.0.txt");
  final mpvSource = Platform.isWindows
      ? "https://github.com/mpv-player/mpv/tree/652a1dd907"
      : "https://github.com/mpv-player/mpv/tree/v0.36.0";

  yield const LicenseEntryWithLineBreaks(
    ["FFmpeg"],
    "This software uses libraries from the FFmpeg project licensed under the "
    "LGPLv3. The source code can be downloaded from "
    "https://ffmpeg.org/releases/ffmpeg-6.0.tar.xz",
  );
  yield LicenseEntryWithLineBreaks(["FFmpeg"], lgpl3);
  yield LicenseEntryWithLineBreaks(["FFmpeg"], gpl3);
  yield LicenseEntryWithLineBreaks(
    ["mpv"],
    "This software uses libmpv licensed under the LGPLv2.1 or later. The "
    "source code can be downloaded from $mpvSource",
  );
  yield LicenseEntryWithLineBreaks(["mpv"], lgpl21);
  yield LicenseEntryWithLineBreaks(["Mbed TLS"], apache2);
}

// versions have to match scripts/libmpv/build.sh
Stream<LicenseEntry> _appImageMediaLibraryLicenses() async* {
  final lgpl21 = await rootBundle.loadString("assets/licenses/LGPL-2.1.txt");

  yield const LicenseEntryWithLineBreaks(
    ["FFmpeg"],
    "This software uses libraries from the FFmpeg project licensed under the "
    "LGPLv2.1 or later. The source code can be downloaded from "
    "https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz",
  );
  yield LicenseEntryWithLineBreaks(["FFmpeg"], lgpl21);
  yield const LicenseEntryWithLineBreaks(
    ["mpv"],
    "This software uses libmpv licensed under the LGPLv2.1 or later. The "
    "source code can be downloaded from "
    "https://github.com/mpv-player/mpv/tree/v0.42.0",
  );
  yield LicenseEntryWithLineBreaks(["mpv"], lgpl21);
  yield const LicenseEntryWithLineBreaks(
    ["libplacebo"],
    "This software uses libplacebo licensed under the LGPLv2.1 or later. The "
    "source code can be downloaded from "
    "https://github.com/haasn/libplacebo/tree/v7.387.0",
  );
  yield LicenseEntryWithLineBreaks(["libplacebo"], lgpl21);
  yield const LicenseEntryWithLineBreaks(
    ["libass"],
    "ISC License\n"
    "\n"
    "Copyright (C) 2006-2016 libass contributors\n"
    "\n"
    "Permission to use, copy, modify, and/or distribute this software for any "
    "purpose with or without fee is hereby granted, provided that the above "
    "copyright notice and this permission notice appear in all copies.\n"
    "\n"
    'THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES '
    "WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF "
    "MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR "
    "ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES "
    "WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN "
    "ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF "
    "OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.",
  );
}

