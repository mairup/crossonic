/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/config/theme.dart';
import 'package:crossonic/data/repositories/themeManager/theme_manager.dart';
import 'package:crossonic/routing/desktop_navigation_history.dart';
import 'package:crossonic/ui/common/database_recovery_banner.dart';
import 'package:crossonic/ui/common/desktop_navigation_gestures.dart';
import 'package:crossonic/ui/common/volume_hud.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// The app shell: theme, router and the global overlays. Built by the
/// [Bootstrapper](package:crossonic/config/bootstrapper.dart) once the
/// startup providers are ready.
class MainApp extends StatelessWidget {
  final RouterConfig<Object> _routerConfig;
  final DesktopNavigationHistory? _navigationHistory;

  const MainApp({
    super.key,
    required this._routerConfig,
    this._navigationHistory,
  });

  @override
  Widget build(BuildContext context) {
    final themeManager = context.read<ThemeManager>();
    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        return ListenableBuilder(
          listenable: themeManager,
          builder: (context, _) {
            var lightPrimary = lightDynamic?.primary;
            var darkPrimary = darkDynamic?.primary;
            if (!themeManager.enableDynamicColors) {
              lightPrimary = null;
              darkPrimary = null;
            }
            lightPrimary ??= Colors.blue;
            darkPrimary ??= Colors.blue;
            return MaterialApp.router(
              title: "Crossonic",
              restorationScopeId: "crossonic_app",
              theme: buildCrossonicTheme(
                seedColor: lightPrimary,
                brightness: Brightness.light,
              ),
              darkTheme: buildCrossonicTheme(
                seedColor: darkPrimary,
                brightness: Brightness.dark,
              ),
              themeMode: themeManager.themeMode,
              debugShowCheckedModeBanner: false,
              routerConfig: _routerConfig,
              builder: (context, child) {
                Widget content = Stack(
                  children: [
                    // needed for audio_video_progress_bar and month_picker_dialog
                    // ignore: deprecated_member_use
                    MaterialUiCompatibilityBridge(child: child!),
                    const Positioned.fill(child: VolumeHud()),
                    // reports a database rebuild/failure after startup; renders
                    // nothing when the database opened normally
                    const Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: DatabaseRecoveryBanner(),
                    ),
                  ],
                );
                final history = _navigationHistory;
                if (history != null) {
                  content = DesktopNavigationGestures(
                    onBack: history.back,
                    onForward: history.forward,
                    canGoBack: () => history.canGoBack,
                    canGoForward: () => history.canGoForward,
                    child: content,
                  );
                }
                return content;
              },
            );
          },
        );
      },
    );
  }
}