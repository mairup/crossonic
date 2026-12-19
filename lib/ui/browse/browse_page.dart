/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/browse/browse_grid_button.dart';
import 'package:crossonic/ui/browse/browse_viewmodel.dart';
import 'package:crossonic/ui/common/album_list_sliver.dart';
import 'package:crossonic/ui/common/artist_list_sliver.dart';
import 'package:crossonic/ui/common/search_input.dart';
import 'package:crossonic/ui/common/song_list_sliver.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

@RoutePage()
class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key});

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  late final BrowseViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = BrowseViewModel(
      subsonicRepository: context.read(),
      musicFolders: context.read(),
      authRepository: context.read(),
      localLibrary: context.read(),
    );
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      child: Builder(
        builder: (context) {
          return ListenableBuilder(
            listenable: _viewModel,
            builder: (context, _) {
              return CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.only(
                      left: 15,
                      right: 15,
                      bottom: 12,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: SearchInput(
                        onSearch: (query) {
                          _viewModel.updateSearchText(query);
                        },
                        restorationId: "browse_page_search",
                      ),
                    ),
                  ),
                  if (!_viewModel.searchMode)
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 8,
                      ),
                      sliver: SliverGrid.extent(
                        maxCrossAxisExtent: 150,
                        childAspectRatio: 4.8 / 5,
                        crossAxisSpacing: 15,
                        mainAxisSpacing: 15,
                        children: [
                          BrowseGridButton(
                            icon: Icons.people,
                            text: "Artists",
                            route: ArtistsRoute(),
                          ),
                          BrowseGridButton(
                            icon: Icons.album,
                            text: "Releases",
                            route: AlbumsRoute(),
                          ),
                          BrowseGridButton(
                            icon: Icons.library_music,
                            text: "Songs",
                            route: SongsRoute(),
                          ),
                          const BrowseGridButton(
                            icon: Icons.theater_comedy,
                            text: "Genres",
                            route: GenresRoute(),
                          ),
                          const BrowseGridButton(
                            icon: Icons.calendar_month,
                            text: "Years",
                            route: YearsRoute(),
                          ),
                          if (_viewModel.supportBPM)
                            const BrowseGridButton(
                              icon: Icons.speed,
                              text: "BPM",
                              route: BpmRoute(),
                            ),
                        ],
                      ),
                    )
                  else ..._searchSlivers(),
                ],
              );
            },
          );
        },
      ),
    );
  }

  List<Widget> _searchSlivers() {
    if (_viewModel.searchStatus == FetchStatus.failure) {
      return const [
        SliverPadding(
          padding: EdgeInsets.only(top: 12),
          sliver: SliverToBoxAdapter(
            child: Center(child: Icon(Icons.wifi_off)),
          ),
        ),
      ];
    }
    if (_viewModel.searchStatus == FetchStatus.loading) {
      return const [
        SliverPadding(
          padding: EdgeInsets.only(top: 12),
          sliver: SliverToBoxAdapter(
            child: Center(child: CircularProgressIndicator.adaptive()),
          ),
        ),
      ];
    }
    if (_viewModel.searchStatus == FetchStatus.success &&
        !_viewModel.hasAnyResults) {
      return const [
        SliverPadding(
          padding: EdgeInsets.only(top: 12),
          sliver: SliverToBoxAdapter(child: Center(child: Text("No results"))),
        ),
      ];
    }
    return [
      if (_viewModel.hasServerResults && _viewModel.hasLocalResults)
        const SliverToBoxAdapter(
          child: BrowseSearchSourceHeader(
            label: "Server",
            icon: Icons.dns_outlined,
          ),
        ),
      ..._searchGroupSlivers(
        artists: _viewModel.artists,
        albums: _viewModel.albums,
        songs: _viewModel.songs,
      ),
      if (_viewModel.hasLocalResults) ...[
        const SliverToBoxAdapter(
          child: BrowseSearchSourceHeader(
            label: "Local",
            icon: Icons.folder_outlined,
          ),
        ),
        ..._searchGroupSlivers(
          artists: _viewModel.localArtists,
          albums: _viewModel.localAlbums,
          songs: _viewModel.localSongs,
        ),
      ],
    ];
  }

  static List<Widget> _searchGroupSlivers({
    required List<Artist> artists,
    required List<Album> albums,
    required List<Song> songs,
  }) => [
    if (artists.isNotEmpty) ...[
      const SliverToBoxAdapter(
        child: BrowseSearchResultSeparator(
          title: "Artists",
          icon: Icons.person,
        ),
      ),
      ArtistListSliver(artists: artists),
    ],
    if (albums.isNotEmpty) ...[
      const SliverToBoxAdapter(
        child: BrowseSearchResultSeparator(
          title: "Releases",
          icon: Icons.album,
        ),
      ),
      AlbumListSliver(albums: albums),
    ],
    if (songs.isNotEmpty) ...[
      const SliverToBoxAdapter(
        child: BrowseSearchResultSeparator(
          title: "Songs",
          icon: Icons.music_note,
        ),
      ),
      SongListSliver(songs: songs),
    ],
  ];
}

class BrowseSearchSourceHeader extends StatelessWidget {
  final String label;
  final IconData icon;
  const BrowseSearchSourceHeader({
    super.key,
    required this.label,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 2),
      child: Row(
        spacing: 6,
        children: [
          Icon(icon, size: 15, color: color),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

class BrowseSearchResultSeparator extends StatelessWidget {
  final String title;
  final IconData icon;
  const BrowseSearchResultSeparator({
    super.key,
    required this.title,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        spacing: 8,
        children: [
          Icon(icon),
          Text(title, style: Theme.of(context).textTheme.bodyLarge),
        ],
      ),
    );
  }
}
