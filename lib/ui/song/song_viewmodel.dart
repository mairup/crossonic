/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

/// Resolves a song share link to its album and queues the album with the
/// current index at the shared song, so play continues from that track
/// through the album.
class SongViewModel extends ChangeNotifier {
  final SubsonicRepository _subsonic;
  final PlaybackManager _playbackManager;

  FetchStatus _status = FetchStatus.initial;

  FetchStatus get status => _status;

  String? _albumId;

  String? get albumId => _albumId;

  SongViewModel({
    required SubsonicRepository subsonicRepository,
    required this._playbackManager,
  }) : _subsonic = subsonicRepository;

  /// Same queue semantics as pressing Play on the album page
  /// ([AlbumViewModel.play] with an index): play-on-next-media-change and a
  /// full queue replacement, never autoplay.
  Future<void> load(String songId) async {
    _status = FetchStatus.loading;
    notifyListeners();
    final songResult = await _subsonic.getSong(songId);
    switch (songResult) {
      case Err():
        _status = FetchStatus.failure;
        notifyListeners();
        return;
      case Ok():
    }
    final albumId = songResult.value.album?.id;
    if (albumId == null) {
      _status = FetchStatus.failure;
      notifyListeners();
      return;
    }
    final albumResult = await _subsonic.getAlbum(albumId);
    switch (albumResult) {
      case Err():
        _status = FetchStatus.failure;
        notifyListeners();
        return;
      case Ok():
    }
    final songs = albumResult.value.songs ?? [];
    final index = songs.indexWhere((s) => s.id == songId);
    if (index < 0) {
      // the song is not on this server's album — treat as missing, same as
      // any unresolvable share link
      _status = FetchStatus.failure;
      notifyListeners();
      return;
    }
    _playbackManager.player.playOnNextMediaChange();
    _playbackManager.queue.replace(songs, index);
    _albumId = albumId;
    _status = FetchStatus.success;
    notifyListeners();
  }
}
