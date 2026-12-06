/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/playlist/playlist_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

class CreatePlaylistViewModel extends ChangeNotifier {
  final PlaylistRepository _repo;

  bool _loading = false;
  bool get loading => _loading;

  CreatePlaylistViewModel({required PlaylistRepository playlistRepository})
    : _repo = playlistRepository;

  Future<Result<String>> create(
    String name, {
    Iterable<Song> songs = const [],
    String description = "",
  }) async {
    _loading = true;
    notifyListeners();
    try {
      // the write target follows the selected items: a playlist created from
      // songs of one server is created on that server, so the track ids added
      // below resolve there; with no items the repository falls back to the
      // first authenticated real server, else local
      final result = await _repo.create(
        name,
        serverId: songs.isNotEmpty ? scopeServerId(songs.first.id) : null,
      );
      switch (result) {
        case Err():
          return result;
        case Ok():
      }
      if (description.isNotEmpty) {
        final descResult = await _repo.updatePlaylistMetadata(
          result.value,
          comment: description,
        );
        switch (descResult) {
          case Err():
            Log.error(
              "Failed to set description of created playlist.",
              e: descResult.error,
            );
          case Ok():
        }
      }
      if (songs.isNotEmpty) {
        final addResult = await _repo.addTracks(result.value, songs);
        switch (addResult) {
          case Err():
            Log.error(
              "Failed to add initial tracks to created playlist.",
              e: addResult.error,
            );
          case Ok():
        }
      }
      return result;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }
}
