/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:collection/collection.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_codec.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_store.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/settings/home_page_layout.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/albums/albums_viewmodel.dart';
import 'package:crossonic/ui/artists/artists_viewmodel.dart';
import 'package:crossonic/ui/common/refresh_scroll_view.dart';
import 'package:crossonic/ui/home/components/artist_list.dart';
import 'package:crossonic/ui/home/components/artist_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/favorite_artists_datasource.dart';
import 'package:crossonic/ui/home/components/favorite_songs_datasource.dart';
import 'package:crossonic/ui/home/components/first_run_folder_card.dart';
import 'package:crossonic/ui/home/components/random_artists_datasource.dart';
import 'package:crossonic/ui/home/components/random_songs_datasource.dart';
import 'package:crossonic/ui/home/components/release_list.dart';
import 'package:crossonic/ui/home/components/release_list_viewmodel.dart';
import 'package:crossonic/ui/home/components/releases_datasource.dart';
import 'package:crossonic/ui/home/components/song_list.dart';
import 'package:crossonic/ui/home/components/song_list_viewmodel.dart';
import 'package:crossonic/ui/home/home_viewmodel.dart';
import 'package:crossonic/ui/songs/songs_viewmodel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

@RoutePage()
class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<HomeViewModel>(
      builder: (context, viewModel, _) {
        return Material(
          child: RefreshScrollView(
            onRefresh: () async {
              await viewModel.refreshAll();
            },
            slivers: viewModel.content.isNotEmpty
                ? [
                    if (viewModel.showFirstRunFolderCard)
                      const SliverPadding(
                        padding: EdgeInsets.fromLTRB(8, 8, 8, 4),
                        sliver: SliverToBoxAdapter(child: FirstRunFolderCard()),
                      ),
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
                    ),
                  ]
                // the empty state is slivers inside the same scroll view too:
                // a non-scrollable Column would leave a fresh install with no
                // home layout unable to pull at all
                : [
                    // a fresh install asks for the folder first, whatever the
                    // home layout says: the card must show with an empty page
                    if (viewModel.showFirstRunFolderCard)
                      const SliverPadding(
                        padding: EdgeInsets.fromLTRB(8, 8, 8, 4),
                        sliver: SliverToBoxAdapter(child: FirstRunFolderCard()),
                      ),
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
            library: context.read<MultiSourceLibrary>(),
          ),
          HomeContentOption.favoriteSongs => FavoriteSongsDataSource(
            library: context.read<MultiSourceLibrary>(),
          ),
          _ => throw Exception(
            "Unknown home content song option: ${option.name}",
          ),
        },
        homeViewModel: context.read(),
        snapshot: _songsSnapshot(option, context),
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
    final mode = switch (option) {
      HomeContentOption.recentlyAddedReleases => AlbumsSortMode.recentlyAdded,
      HomeContentOption.randomReleases => AlbumsSortMode.random,
      HomeContentOption.favoriteReleases => AlbumsSortMode.starred,
      HomeContentOption.recentlyPlayedReleases => AlbumsSortMode.recentlyPlayed,
      HomeContentOption.frequentlyPlayedReleases =>
        AlbumsSortMode.frequentlyPlayed,
      _ => throw Exception(
        "Unknown home content release option: ${option.name}",
      ),
    };
    return ChangeNotifierProvider(
      create: (context) => HomeReleaseListViewModel(
        refreshStream: refreshStream,
        dataSource: ReleasesDataSource(
          mode: mode,
          library: context.read<MultiSourceLibrary>(),
        ),
        homeViewModel: context.read(),
        snapshot: HomeSectionSnapshot<Album>(
          sectionKey: 'releases:${mode.name}:20',
          store: context.read<HomeSnapshotStore>(),
          pageSize: 20,
          encode: encodeAlbumSnapshot,
          decode: decodeAlbumSnapshot,
          seedSensitive: mode == AlbumsSortMode.random,
        ),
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
            library: context.read<MultiSourceLibrary>(),
          ),
          HomeContentOption.favoriteArtists => FavoriteArtistsDataSource(
            library: context.read<MultiSourceLibrary>(),
          ),
          _ => throw Exception(
            "Unknown home content artist option: ${option.name}",
          ),
        },
        homeViewModel: context.read(),
        snapshot: _artistsSnapshot(option, context),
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

  /// The persisted snapshot of the song section. The key and the page size
  /// mirror the section's render parameters — the view model reads
  /// `get(10)` — and the random section draws with the home seed, so its
  /// snapshot only counts as fresh when the seed matches.
  HomeSectionSnapshot<Song> _songsSnapshot(
    HomeContentOption option,
    BuildContext context,
  ) {
    final random = option == HomeContentOption.randomSongs;
    return HomeSectionSnapshot<Song>(
      sectionKey: 'songs:${random ? 'random' : 'favorite'}:10',
      store: context.read<HomeSnapshotStore>(),
      pageSize: 10,
      encode: encodeSongSnapshot,
      decode: decodeSongSnapshot,
      seedSensitive: random,
    );
  }

  /// The persisted snapshot of the artist section, keyed and sized like the
  /// song section's (`get(20)`); the random section is seed-sensitive.
  HomeSectionSnapshot<Artist> _artistsSnapshot(
    HomeContentOption option,
    BuildContext context,
  ) {
    final random = option == HomeContentOption.randomArtists;
    return HomeSectionSnapshot<Artist>(
      sectionKey: 'artists:${random ? 'random' : 'favorite'}:20',
      store: context.read<HomeSnapshotStore>(),
      pageSize: 20,
      encode: encodeArtistSnapshot,
      decode: decodeArtistSnapshot,
      seedSensitive: random,
    );
  }
}
