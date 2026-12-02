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
/// current index at the shared song: the queue is readied so that pressing
/// play continues from that track through the album. No autoplay.
class SongViewModel extends ChangeNotifier {
  final SubsonicRepository _subsonic;
  final PlaybackManager _playbackManager;

  FetchStatus _status = FetchStatus.initial;

  FetchStatus get status => _status;

  String? _albumId;

  String? get albumId => _albumId;

  bool _disposed = false;

  /// The page disposes this view model while a fetch is in flight (backing
  /// out of a SongPage, a stack rebuild), so post-await notifications must
  /// not write to a dead ChangeNotifier.
  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  SongViewModel({
    required SubsonicRepository subsonicRepository,
    required this._playbackManager,
  }) : _subsonic = subsonicRepository;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Same queue semantics as the album page (full queue replacement with the
  /// current index at [songId]), except playback is not armed: a share link
  /// readies the queue and the user presses play.
  Future<void> load(String songId) async {
    _status = FetchStatus.loading;
    notifyListeners();
    final songResult = await _subsonic.getSong(songId);
    switch (songResult) {
      case Err():
        _status = FetchStatus.failure;
        _notify();
        return;
      case Ok():
    }
    final albumId = songResult.value.album?.id;
    if (albumId == null) {
      _status = FetchStatus.failure;
      _notify();
      return;
    }
    final albumResult = await _subsonic.getAlbum(albumId);
    switch (albumResult) {
      case Err():
        _status = FetchStatus.failure;
        _notify();
        return;
      case Ok():
    }
    final songs = albumResult.value.songs ?? [];
    // the shared id may be raw (a share link) while the album's songs carry
    // namespaced ids: compare against the id the repository resolved for the
    // fetched song
    final index = songs.indexWhere((s) => s.id == songResult.value.id);
    if (index < 0) {
      // the song is not on this server's album — treat as missing, same as
      // any unresolvable share link
      _status = FetchStatus.failure;
      _notify();
      return;
    }
    _playbackManager.queue.replace(songs, index);
    // no playOnNextMediaChange: the queue is readied with the shared song
    // current, playback starts when the user presses play
    _albumId = albumId;
    _status = FetchStatus.success;
    _notify();
  }
}
