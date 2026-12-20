/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/playlist/playlist_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/integrate_appimage.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/common/auto_hide_fab.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/main/layout_mode.dart';
import 'package:crossonic/ui/main/music_folders_button.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_collapsed.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_desktop.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_expanded.dart';
import 'package:crossonic/ui/main/now_playing/now_playing_viewmodel.dart';
import 'package:crossonic/ui/main/queue_fab.dart';
import 'package:crossonic/ui/main/server_picker_button.dart';
import 'package:crossonic/version_checker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:predictive_transition/predictive_transition.dart';
import 'package:provider/provider.dart';
import 'package:sliding_up_panel/sliding_up_panel.dart';

@RoutePage()
class MainPage extends StatefulWidget {
  const MainPage({super.key});

  @override
  State<MainPage> createState() => _MainPageState();
}

class _MainPageState extends State<MainPage> with WidgetsBindingObserver {
  late final NowPlayingViewModel _nowPlayingViewModel;
  late final HomeViewModel _homeViewModel;
  late final LayoutModeManager _layoutModeManager;

  final _slidingUpPanelController = PanelController();

  var _collapsedVisible = true;
  var _expandedVisible = false;
  var _wasStopped = false;

  @override
  void initState() {
    super.initState();
    _nowPlayingViewModel = NowPlayingViewModel(
      playbackManager: context.read(),
      favoritesRepository: context.read(),
      downloader: context.read(),
    );
    _homeViewModel = HomeViewModel(
      settings: context.read<SettingsRepository>().homeLayout,
      subsonicRepository: context.read(),
      musicFolders: context.read(),
      localLibrary: context.read<LocalLibrarySource>(),
      downloader: context.read<SongDownloader>(),
      authRepository: context.read<AuthRepository>(),
    );
    _layoutModeManager = LayoutModeManager();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _homeViewModel.onResumed();
  }

  void _closePanelIfAttached() {
    if (_slidingUpPanelController.isAttached) {
      _slidingUpPanelController.close();
    }
  }

  // Back press while the panel is expanded closes it instead of navigating.
  // Returning false leaves the event to the router.
  Future<bool> _closeExpandedNowPlaying() async {
    if (!_expandedVisible) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    if (!_slidingUpPanelController.isAttached) return false;
    _slidingUpPanelController.close();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      // reports to the platform that back is handled, the listener below runs
      // before the routers get the event
      canPop: !_expandedVisible,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _closeExpandedNowPlaying();
      },
      child: BackButtonListener(
        onBackButtonPressed: _closeExpandedNowPlaying,
        child: _buildContent(context, theme),
      ),
    );
  }

  static const _tabs = [
    _MainTab(
      route: HomeRoute(),
      routeName: HomeRoute.name,
      label: "Home",
      icon: Icons.home_outlined,
      selectedIcon: Icons.home,
    ),
    _MainTab(
      route: BrowseRoute(),
      routeName: BrowseRoute.name,
      label: "Browse",
      icon: Icons.library_music_outlined,
      selectedIcon: Icons.library_music,
    ),
    _MainTab(
      route: PlaylistsRoute(),
      routeName: PlaylistsRoute.name,
      label: "Playlists",
      icon: Icons.queue_music_outlined,
      selectedIcon: Icons.queue_music,
    ),
  ];

  Widget _buildContent(BuildContext context, ThemeData theme) {
    final settingsIndex = _tabs.length;
    return VersionChecker(
      child: IntegrateAppImage(
        child: AutoHideFABDetector(
          child: ChangeNotifierProvider.value(
            value: _homeViewModel,
            builder: (context, _) {
              return Theme(
                data: theme.copyWith(
                  pageTransitionsTheme: PageTransitionsTheme(
                    builders: <TargetPlatform, PageTransitionsBuilder>{
                      ...theme.pageTransitionsTheme.builders,
                      TargetPlatform.android:
                          const PredictiveFullscreenPageTransitionsBuilder(),
                    },
                  ),
                ),
                child: AutoTabsRouter(
                  routes: [for (final tab in _tabs) tab.route],
                  homeIndex: 0,
                  builder: (context, child) {
                    final tabsRouter = AutoTabsRouter.of(context);

                    Future<void> switchTab(int index) async {
                      _closePanelIfAttached();

                      if (index == settingsIndex) {
                        context.router.push(const SettingsRoute());
                        return;
                      }

                      final tab = index >= 0 && index < _tabs.length
                          ? _tabs[index]
                          : null;
                      final targetRoute = tab?.route;
                      final targetRouteName = tab?.routeName ?? "";

                      final router = tabsRouter.stackRouterOfIndex(index);

                      if (index == tabsRouter.activeIndex) {
                        if (router != null) {
                          if (router.stack.isNotEmpty &&
                              router.stack.first.name == targetRouteName) {
                            if (router.canPop(ignoreParentRoutes: true)) {
                              router.popUntilRoot();
                            } else if (index == 0) {
                              context.read<HomeViewModel>().refresh(false);
                            }
                          } else if (targetRoute != null) {
                            router.replaceAll([targetRoute]);
                          }
                        }
                        return;
                      }

                      switch (index) {
                        case 0:
                          context.read<HomeViewModel>().refresh(false);
                        case 2:
                          context.read<PlaylistRepository>().refresh();
                      }
                      tabsRouter.setActiveIndex(index);

                      final destRouter = tabsRouter.stackRouterOfIndex(index);
                      if (destRouter != null) {
                        rootTabStack(
                          destRouter,
                          targetRoute: targetRoute,
                          targetRouteName: targetRouteName,
                          // on web the URL is re-derived from browser history
                          // when the tab is revived from background, so the
                          // destination tab is always reset to its root there
                          resetToRoot: kIsWeb,
                        );
                      }
                    }

                    return ChangeNotifierProvider.value(
                      value: _layoutModeManager,
                      builder: (context, _) {
                        return OrientationBuilder(
                          builder: (BuildContext context, Orientation orientation) {
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              if (!mounted) return;
                              _layoutModeManager.update(
                                orientation == Orientation.landscape,
                              );
                            });
                            return ListenableBuilder(
                              listenable: _nowPlayingViewModel,
                              builder: (context, _) {
                                final Widget body;
                                if (orientation == Orientation.portrait) {
                                  final stopped =
                                      _nowPlayingViewModel.playbackStatus ==
                                      PlaybackStatus.stopped;
                                  if (stopped != _wasStopped) {
                                    _wasStopped = stopped;
                                    if (stopped) {
                                      WidgetsBinding.instance
                                          .addPostFrameCallback((_) {
                                            if (!mounted ||
                                                !_slidingUpPanelController
                                                    .isAttached) {
                                              return;
                                            }
                                            _slidingUpPanelController.close();
                                          });
                                    }
                                  }
                                  final bottomPadding = MediaQuery.of(context)
                                      .viewPadding
                                      .bottom;
                                  body = LayoutBuilder(
                                    builder: (context, constraints) =>
                                        SlidingUpPanel(
                                          minHeight: stopped ? 0 : 53,
                                          maxHeight: stopped
                                              ? 0
                                              : constraints.maxHeight,
                                          borderRadius: BorderRadius.zero,
                                          controller: _slidingUpPanelController,
                                          collapsed: Visibility(
                                            visible:
                                                _collapsedVisible && !stopped,
                                            child: NowPlayingCollapsed(
                                              panelController:
                                                  _slidingUpPanelController,
                                              viewModel: _nowPlayingViewModel,
                                            ),
                                          ),
                                          panelBuilder: (_) => Visibility(
                                            visible: _expandedVisible,
                                            child: NowPlayingExpanded(
                                              panelController:
                                                  _slidingUpPanelController,
                                              viewModel: _nowPlayingViewModel,
                                            ),
                                          ),
                                          onPanelSlide: (position) {
                                            if (!_collapsedVisible ||
                                                !_expandedVisible) {
                                              setState(() {
                                                _collapsedVisible = true;
                                                _expandedVisible = true;
                                              });
                                            }
                                          },
                                          onPanelClosed: () {
                                            if (!_collapsedVisible ||
                                                _expandedVisible) {
                                              setState(() {
                                                _collapsedVisible = true;
                                                _expandedVisible = false;
                                              });
                                            }
                                          },
                                          onPanelOpened: () {
                                            if (_collapsedVisible ||
                                                !_expandedVisible) {
                                              setState(() {
                                                _collapsedVisible = false;
                                                _expandedVisible = true;
                                              });
                                            }
                                          },
                                          // an opened panel covers the page
                                          // below, disabled tickers keep its
                                          // route from taking the predictive
                                          // back gesture
                                          body: TickerMode(
                                            enabled: _collapsedVisible,
                                            child: Scaffold(
                                              appBar: AppBar(
                                                title:
                                                    !tabsRouter
                                                            .activeRouterCanPop() &&
                                                        tabsRouter
                                                                .activeIndex ==
                                                            0
                                                    ? const ServerPickerButton()
                                                    : PageTitle(
                                                        router: tabsRouter,
                                                      ),
                                                leading:
                                                    tabsRouter
                                                        .activeRouterCanPop()
                                                    ? const AutoLeadingButton()
                                                    : null,
                                                forceMaterialTransparency: true,
                                                actions: [
                                                  const MusicFoldersButton(),
                                                  IconButton(
                                                    icon: const Icon(
                                                      Icons.settings,
                                                    ),
                                                    onPressed: () {
                                                      context.router.push(
                                                        const SettingsRoute(),
                                                      );
                                                    },
                                                  ),
                                                ],
                                              ),
                                              body: Padding(
                                                padding: EdgeInsets.only(
                                                  bottom:
                                                      (stopped ? 58 : 111) +
                                                      bottomPadding,
                                                ),
                                                child: SafeArea(child: child),
                                              ),
                                            ),
                                          ),
                                        ),
                                  );
                                } else {
                                  if (!_collapsedVisible || _expandedVisible) {
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (!mounted) return;
                                          setState(() {
                                            _collapsedVisible = true;
                                            _expandedVisible = false;
                                          });
                                        });
                                  }
                                  _closePanelIfAttached();
                                  body = Scaffold(
                                    appBar: AppBar(
                                      title:
                                          !tabsRouter.activeRouterCanPop() &&
                                              tabsRouter.activeIndex == 0
                                          ? const ServerPickerButton()
                                          : PageTitle(router: tabsRouter),
                                      forceMaterialTransparency: true,
                                      leading: tabsRouter.activeRouterCanPop()
                                          ? const AutoLeadingButton()
                                          : null,
                                      actions: [
                                        if (!tabsRouter.activeRouterCanPop() &&
                                            tabsRouter.activeIndex == 0)
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            child: IconButton(
                                              onPressed: () {
                                                context
                                                    .read<HomeViewModel>()
                                                    .refresh(true);
                                              },
                                              icon: const Icon(Icons.refresh),
                                            ),
                                          ),
                                        const MusicFoldersButton(),
                                        const SizedBox(width: 8),
                                      ],
                                    ),
                                    floatingActionButton: QueueFab(
                                      nowPlayingViewModel: _nowPlayingViewModel,
                                    ),
                                    body: Column(
                                      children: [
                                        Expanded(
                                          child: SafeArea(
                                            bottom: false,
                                            child: child,
                                          ),
                                        ),
                                        ListenableBuilder(
                                          listenable: _nowPlayingViewModel,
                                          builder: (context, _) {
                                            if (_nowPlayingViewModel
                                                    .playbackStatus ==
                                                PlaybackStatus.stopped) {
                                              return const SizedBox.shrink();
                                            }
                                            return NowPlayingDesktop(
                                              viewModel: _nowPlayingViewModel,
                                            );
                                          },
                                        ),
                                      ],
                                    ),
                                  );
                                }
                                return Row(
                                  children: [
                                    if (orientation == Orientation.landscape)
                                      Row(
                                        children: [
                                          NavigationRail(
                                            selectedIndex:
                                                tabsRouter.activeIndex,
                                            onDestinationSelected: switchTab,
                                            labelType:
                                                NavigationRailLabelType.all,
                                            destinations: [
                                              for (final tab in _tabs)
                                                NavigationRailDestination(
                                                  icon: Icon(tab.icon),
                                                  selectedIcon: Icon(
                                                    tab.selectedIcon,
                                                  ),
                                                  label: Text(tab.label),
                                                ),
                                              const NavigationRailDestination(
                                                icon: Icon(Icons.settings),
                                                selectedIcon: Icon(
                                                  Icons.settings,
                                                ),
                                                label: Text("Settings"),
                                              ),
                                            ],
                                          ),
                                          const VerticalDivider(
                                            thickness: 1,
                                            width: 1,
                                          ),
                                        ],
                                      ),
                                    Expanded(
                                      child: Scaffold(
                                        body: body,
                                        floatingActionButton: QueueFab(
                                          nowPlayingViewModel:
                                              _nowPlayingViewModel,
                                          hide:
                                              tabsRouter.activeIndex == 2 &&
                                              !tabsRouter.activeRouterCanPop(
                                                ignorePagelessRoutes: true,
                                              ),
                                        ),
                                        bottomNavigationBar:
                                            orientation == Orientation.portrait
                                            ? BottomNavigationBar(
                                                type:
                                                    BottomNavigationBarType.fixed,
                                                useLegacyColorScheme: false,
                                                currentIndex:
                                                    tabsRouter.activeIndex,
                                                onTap: switchTab,
                                                items: [
                                                  for (
                                                    var i = 0;
                                                    i < _tabs.length;
                                                    i++
                                                  )
                                                    BottomNavigationBarItem(
                                                      icon: Icon(
                                                        tabsRouter
                                                                    .activeIndex ==
                                                                i
                                                            ? _tabs[i]
                                                                  .selectedIcon
                                                            : _tabs[i].icon,
                                                      ),
                                                      label: _tabs[i].label,
                                                    ),
                                                ],
                                              )
                                            : null,
                                      ),
                                    ),
                                  ],
                                );
                              },
                            );
                          },
                        );
                      },
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _homeViewModel.dispose();
    _nowPlayingViewModel.dispose();
    _layoutModeManager.dispose();
    super.dispose();
  }
}

class _MainTab {
  final PageRouteInfo route;
  final String routeName;
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  const _MainTab({
    required this.route,
    required this.routeName,
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });
}

/// Roots [router]'s stack at [targetRouteName] when it isn't already rooted
/// there (stack was built from a deep URL), and pops it to the root when
/// [resetToRoot] is set (web, where the URL defines the tab root on reload).
void rootTabStack(
  StackRouter router, {
  required PageRouteInfo? targetRoute,
  required String targetRouteName,
  required bool resetToRoot,
}) {
  if (router.stack.isEmpty || targetRoute == null) return;
  if (router.stack.first.name == targetRouteName) {
    if (resetToRoot && router.canPop(ignoreParentRoutes: true)) {
      router.popUntilRoot();
    }
  } else {
    router.replaceAll([targetRoute]);
  }
}

class PageTitle extends StatefulWidget {
  final TabsRouter router;

  const PageTitle({super.key, required this.router});

  @override
  State<PageTitle> createState() => _PageTitleState();
}

class _PageTitleState extends State<PageTitle> {
  int _retryCounter = 0;

  @override
  Widget build(BuildContext context) {
    final title = widget.router.topPage?.routeData.title(context) ?? "";
    if (title.isEmpty) {
      if (_retryCounter < 10) {
        Future.delayed(const Duration(milliseconds: 10), () {
          if (!mounted) return;
          setState(() {
            _retryCounter++;
          });
        });
      }
    } else {
      _retryCounter = 0;
    }
    return Text(title);
  }
}
