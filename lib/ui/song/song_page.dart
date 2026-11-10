/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:auto_route/auto_route.dart';
import 'package:crossonic/routing/router.gr.dart';
import 'package:crossonic/ui/common/toast.dart';
import 'package:crossonic/ui/song/song_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Transient route for song share links. Songs have no detail page, so this
/// page only resolves the song to its album, opens the album page, and pops
/// itself away — the queue is set by the viewmodel. A song that doesn't
/// resolve gets the "Item not found" toast and the page pops back to where
/// the app came from.
@RoutePage()
class SongPage extends StatefulWidget {
  final String songId;

  const SongPage({super.key, @PathParam("id") required this.songId});

  @override
  State<SongPage> createState() => _SongPageState();
}

class _SongPageState extends State<SongPage> {
  late final SongViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = SongViewModel(
      subsonicRepository: context.read(),
      playbackManager: context.read(),
    );
    _resolve();
  }

  Future<void> _resolve() async {
    await _viewModel.load(widget.songId);
    if (!mounted) return;
    final router = context.router;
    if (_viewModel.status == FetchStatus.success) {
      router.push(AlbumRoute(albumId: _viewModel.albumId!));
    } else {
      Toast.show(context, "Item not found");
    }
    // the page is transient: pop it so back from the album page (or from
    // the page the deep link landed on, on failure) skips the song route
    router.pop();
  }

  @override
  Widget build(BuildContext context) {
    return const Material(
      child: Center(child: CircularProgressIndicator.adaptive()),
    );
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }
}
