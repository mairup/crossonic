/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';

class LocalViewModel extends ChangeNotifier {
  final LocalLibrarySource _library;
  final SubsonicRepository _subsonic;

  FetchStatus _status = FetchStatus.initial;
  FetchStatus get status => _status;

  List<Album> _recentAlbums = const [];
  List<Album> get recentAlbums => _recentAlbums;

  List<Artist> _artists = const [];
  List<Artist> get artists => _artists;

  List<Song> _songs = const [];
  List<Song> get songs => _songs;

  bool _busy = false;
  bool get busy => _busy;

  bool _disposed = false;

  /// Bumped per [load]; a load that is no longer the latest drops its result.
  int _loadSeq = 0;

  bool get hasFolder => _library.hasFolder;
  bool get scanning => _library.scanning;
  String get folderDisplay => _library.folderDisplay;

  bool get isEmpty =>
      _recentAlbums.isEmpty && _artists.isEmpty && _songs.isEmpty;

  LocalViewModel({
    required LocalLibrarySource localLibrary,
    required SubsonicRepository subsonicRepository,
  }) : _library = localLibrary,
       _subsonic = subsonicRepository {
    // the library notifies on folder changes and around every scan
    _library.addListener(load);
    unawaited(load());
  }

  Future<void> load() async {
    if (_disposed) return;
    final seq = ++_loadSeq;
    if (!_library.hasFolder) {
      _recentAlbums = const [];
      _artists = const [];
      _songs = const [];
      _status = FetchStatus.success;
      notifyListeners();
      return;
    }

    _status = FetchStatus.loading;
    notifyListeners();

    const local = AuthRepository.localServerId;
    final (albums, artists, songs) = await (
      _subsonic.getAlbums(AlbumsSortMode.recentlyAdded, 20, 0, null, local),
      _subsonic.getArtists(serverId: local),
      _subsonic.getRandomSongs(count: 15, serverId: local),
    ).wait;
    if (_disposed || seq != _loadSeq) return;

    _recentAlbums = switch (albums) {
      Ok(:final value) => value.toList(),
      Err() => const [],
    };
    _artists = switch (artists) {
      Ok(:final value) => value.take(20).toList(),
      Err() => const [],
    };
    _songs = switch (songs) {
      Ok(:final value) => value.toList(),
      Err() => const [],
    };
    _status = albums is Err && artists is Err && songs is Err
        ? FetchStatus.failure
        : FetchStatus.success;
    notifyListeners();
  }

  /// Pull-to-refresh: rescans the configured folder. The scan's completion
  /// notifies the library, which reloads every section.
  Future<void> refresh() async {
    if (!_library.hasFolder) return;
    try {
      await _library.scan();
    } on Exception catch (e, st) {
      Log.warn("local library rescan failed", e: e, st: st);
      await load();
    }
  }

  Future<Result<bool>> pickFolder() async {
    if (_busy) return const Result.ok(false);
    _busy = true;
    notifyListeners();
    try {
      return await _library.pickFolder();
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _library.removeListener(load);
    super.dispose();
  }
}
