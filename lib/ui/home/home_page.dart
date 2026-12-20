/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:collection/collection.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/albums/albums_viewmodel.dart';
import 'package:crossonic/ui/artists/artists_viewmodel.dart';
import 'package:crossonic/ui/common/buttons.dart';
import 'package:crossonic/ui/common/refresh_scroll_view.dart';
import 'package:crossonic/ui/home/components/artist_list.dart';
import 'package:crossonic/ui/home/components/artist_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/favorite_artists_datasource.dart';
import 'package:crossonic/ui/home/components/favorite_songs_datasource.dart';
import 'package:crossonic/ui/home/components/random_artists_datasource.dart';
import 'package:crossonic/ui/home/components/random_songs_datasource.dart';
import 'package:crossonic/ui/home/components/release_list.dart';
import 'package:crossonic/ui/home/components/release_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/releases_datasource.dart';
import 'package:crossonic/ui/home/components/song_list.dart';
import 'package:crossonic/ui/home/components/song_list_viewmodel.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/songs/songs_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/result_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

@RoutePage()
class HomePage extends StatelessWidget {
  const HomePage({super.key});

  Future<void> _pickLocalFolder(
    BuildContext context,
    HomeViewModel viewModel,
  ) async {
    final result = await viewModel.pickLocalFolder();
    if (!context.mounted) return;
    switch (result) {
      case Ok(value: true):
        toastResult(context, result, successMsg: "Local music folder updated");
      case Ok(value: false):
        break;
      case Err():
        toastResult(context, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Consumer<HomeViewModel>(
      builder: (context, viewModel, _) {
        if (viewModel.isLocalActive && !viewModel.localHasFolder) {
          return Material(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 12,
                        children: [
                          Row(
                            spacing: 10,
                            children: [
                              Icon(
                                Icons.folder_outlined,
                                color: theme.colorScheme.primary,
                              ),
                              Text(
                                "Local Music",
                                style: theme.textTheme.titleMedium,
                              ),
                            ],
                          ),
                          Text(
                            "Choose a folder on this device to browse and play your personal music library.",
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Button(
                            icon: Icons.folder_open,
                            enabled: !viewModel.localBusy,
                            onPressed: () =>
                                _pickLocalFolder(context, viewModel),
                            child: const Text("Choose folder"),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return Material(
          child: RefreshScrollView(
            onRefresh: () async {
              await viewModel.refreshAll();
            },
            slivers: [
              if (viewModel.isLocalActive) ...[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
                  sliver: SliverToBoxAdapter(
                    child: Row(
                      children: [
                        Icon(
                          Icons.folder_outlined,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            viewModel.localFolderDisplay,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          tooltip: "Rescan folder",
                          icon: const Icon(Icons.refresh),
                          onPressed:
                              viewModel.localBusy || viewModel.localScanning
                              ? null
                              : viewModel.rescanLocalFolder,
                        ),
                        IconButton(
                          tooltip: "Change folder",
                          icon: const Icon(Icons.folder_open),
                          onPressed: viewModel.localBusy
                              ? null
                              : () => _pickLocalFolder(context, viewModel),
                        ),
                      ],
                    ),
                  ),
                ),
                if (viewModel.localScanning)
                  const SliverToBoxAdapter(child: LinearProgressIndicator()),
              ],
              if (viewModel.content.isNotEmpty)
                ...viewModel.content.mapIndexed(
                  (i, o) => SliverPadding(
                    key: ValueKey("$i-${o.name}"),
                    padding: const EdgeInsets.only(bottom: 4),
                    sliver: _optionToWidget(
                      o,
                      viewModel.refreshStream,
                      viewModel.seed,
                    ),
                  ),
                )
              else
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.all(12),
                      child: Text(
                        "Visit Settings‑>Home Layout to configure the content of this page.",
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _optionToWidget(
    HomeContentOption option,
    Stream refreshStream,
    String? seed,
  ) {
    switch (option) {
      case HomeContentOption.favoriteSongs:
        return _songsWidget(option, refreshStream, null);
      case HomeContentOption.randomSongs:
        return _songsWidget(
          option,
          refreshStream.where((refreshRandom) => refreshRandom || seed != null),
          seed,
        );
      case HomeContentOption.recentlyAddedReleases:
      case HomeContentOption.favoriteReleases:
      case HomeContentOption.recentlyPlayedReleases:
      case HomeContentOption.frequentlyPlayedReleases:
        return _releasesWidget(option, refreshStream, null);
      case HomeContentOption.randomReleases:
        return _releasesWidget(
          option,
          refreshStream.where((refreshRandom) => refreshRandom || seed != null),
          seed,
        );
      case HomeContentOption.favoriteArtists:
        return _artistsWidget(option, refreshStream, null);
      case HomeContentOption.randomArtists:
        return _artistsWidget(
          option,
          refreshStream.where((refreshRandom) => refreshRandom || seed != null),
          seed,
        );
    }
  }

  Widget _songsWidget(
    HomeContentOption option,
    Stream? refreshStream,
    String? seed,
  ) {
    return ChangeNotifierProvider(
      create: (context) => HomeSongListViewModel(
        refreshStream: refreshStream,
        dataSource: switch (option) {
          HomeContentOption.randomSongs => RandomSongsDataSource(
            repository: context.read(),
          ),
          HomeContentOption.favoriteSongs => FavoriteSongsDataSource(
            repository: context.read(),
          ),
          _ => throw Exception(
            "Unknown home content song option: ${option.name}",
          ),
        },
        homeViewModel: context.read(),
      ),
      child: HomeSongList(
        title: HomeLayoutSettings.optionTitle(option),
        route: SongsRoute(
          mode: switch (option) {
            HomeContentOption.randomSongs => SongsPageMode.random,
            HomeContentOption.favoriteSongs => SongsPageMode.favorites,
            _ => throw Exception(
              "Unknown home content song option: ${option.name}",
            ),
          }.name,
          initialSeed: seed,
        ),
      ),
    );
  }

  Widget _releasesWidget(
    HomeContentOption option,
    Stream? refreshStream,
    String? seed,
  ) {
    return ChangeNotifierProvider(
      create: (context) => HomeReleaseListViewModel(
        refreshStream: refreshStream,
        dataSource: switch (option) {
          HomeContentOption.recentlyAddedReleases => ReleasesDataSource(
            mode: AlbumsSortMode.recentlyAdded,
            repository: context.read(),
          ),
          HomeContentOption.randomReleases => ReleasesDataSource(
            mode: AlbumsSortMode.random,
            repository: context.read(),
          ),
          HomeContentOption.favoriteReleases => ReleasesDataSource(
            mode: AlbumsSortMode.starred,
            repository: context.read(),
          ),
          HomeContentOption.recentlyPlayedReleases => ReleasesDataSource(
            mode: AlbumsSortMode.recentlyPlayed,
            repository: context.read(),
          ),
          HomeContentOption.frequentlyPlayedReleases => ReleasesDataSource(
            mode: AlbumsSortMode.frequentlyPlayed,
            repository: context.read(),
          ),
          _ => throw Exception(
            "Unknown home content release option: ${option.name}",
          ),
        },
        homeViewModel: context.read(),
      ),
      child: HomeReleaseList(
        title: HomeLayoutSettings.optionTitle(option),
        route: AlbumsRoute(
          mode: switch (option) {
            HomeContentOption.recentlyAddedReleases =>
              AlbumsPageMode.recentlyAdded,
            HomeContentOption.randomReleases => AlbumsPageMode.random,
            HomeContentOption.favoriteReleases => AlbumsPageMode.favorites,
            HomeContentOption.recentlyPlayedReleases =>
              AlbumsPageMode.recentlyPlayed,
            HomeContentOption.frequentlyPlayedReleases =>
              AlbumsPageMode.frequentlyPlayed,
            _ => throw Exception(
              "Unknown home content release option: ${option.name}",
            ),
          }.name,
          initialSeed: seed,
        ),
      ),
    );
  }

  Widget _artistsWidget(
    HomeContentOption option,
    Stream? refreshStream,
    String? seed,
  ) {
    return ChangeNotifierProvider(
      create: (context) => HomeArtistListViewModel(
        refreshStream: refreshStream,
        dataSource: switch (option) {
          HomeContentOption.randomArtists => RandomArtistsDataSource(
            repository: context.read(),
          ),
          HomeContentOption.favoriteArtists => FavoriteArtistsDataSource(
            repository: context.read(),
          ),
          _ => throw Exception(
            "Unknown home content artist option: ${option.name}",
          ),
        },
        homeViewModel: context.read(),
      ),
      child: HomeArtistList(
        title: HomeLayoutSettings.optionTitle(option),
        route: ArtistsRoute(
          initialSort: switch (option) {
            HomeContentOption.randomArtists => ArtistsPageMode.random,
            HomeContentOption.favoriteArtists => ArtistsPageMode.favorites,
            _ => throw Exception(
              "Unknown home content artist option: ${option.name}",
            ),
          }.name,
          initialSeed: seed,
        ),
      ),
    );
  }
}
