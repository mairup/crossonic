/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/drift.dart';

class _Scrobble {
  String songId;
  DateTime time;
  Duration listenDuration;
  Duration? songDuration;

  _Scrobble({
    required this.songId,
    required this.time,
    required this.listenDuration,
    required this.songDuration,
  });
}

class Scrobbler {
  static const scrobbleCacheKey = "scrobble-cache";

  final SubsonicService _subsonic;
  final Database _db;
  final AuthRepository _auth;

  _Scrobble? _current;
  bool _submitting = false;
  bool _playing = false;
  DateTime? _playingSince;

  Scrobbler.enable({
    required PlaybackManager playbackManager,
    required Database database,
    required AuthRepository authRepository,
    required SubsonicService subsonicService,
  }) : _db = database,
       _subsonic = subsonicService,
       _auth = authRepository {
    _auth.addListener(_onAuthChanged);
    playbackManager.queue.current.listen(_onCurrentChanged);
    playbackManager.player.playbackStatus.listen(_onPlaybackStatusChanged);
  }

  /// The server a song id belongs to: the one namespacing it, or null for an
  /// unscoped id, which is served by the active server.
  String? _serverOf(String songId) => scopeServerId(songId) ?? _auth.activeServerId;

  /// The connection a scrobble is sent to: the owning server's, the active
  /// server's for an unscoped id.
  Connection _conOf(String songId) {
    final serverId = _serverOf(songId);
    return serverId != null ? _auth.connectionFor(serverId) : _auth.con;
  }

  Future<void> _onCurrentChanged(Song? song) async {
    Log.trace("song change detected: ${song?.title} (${song?.id})");
    await _updateCurrent();
    _current = null;
    await _submitScrobbles();
    if (song == null) {
      return;
    }
    Log.trace("updating current scrobble data");
    _current = _Scrobble(
      songId: song.id,
      time: DateTime.now(),
      listenDuration: Duration.zero,
      songDuration: song.duration,
    );
    Log.debug("uploading playing now: ${song.title} (${song.id}");
    final result = await _subsonic.scrobble(
      _conOf(_current!.songId),
      [
        (
          songId: scopeRawId(_current!.songId),
          time: _current!.time,
          listenDuration: _current!.listenDuration,
        ),
      ],
      false,
      false,
    );
    if (result is Err) {
      Log.warn("Failed to upload now playing", e: result.error);
    }
  }

  Future<void> _onPlaybackStatusChanged(PlaybackStatus status) async {
    await _setPlaying(status == PlaybackStatus.playing);
  }

  Timer? _storeCurrentTimer;

  Future<void> _setPlaying(bool playing) async {
    if (_playing == playing) return;
    _playing = playing;
    await _updateCurrent();
    if (_playing) {
      _storeCurrentTimer ??= Timer.periodic(const Duration(seconds: 10), (
        timer,
      ) async {
        if (_current == null) return;
        await _updateCurrent();
      });
    } else {
      _storeCurrentTimer?.cancel();
      _storeCurrentTimer = null;
    }
  }

  Future<void> _submitScrobbles() async {
    if (!_auth.isAuthenticated) return;
    if (_submitting) return;
    _submitting = true;
    try {
      final all = await _db.managers.scrobbleTable
          .filter(
            (f) => (f.songId(_current?.songId) & f.startTime(_current?.time))
                .not(),
          )
          .get();

      final byServer = <String?, List<ScrobbleTableData>>{};
      for (final s in all) {
        byServer.putIfAbsent(_serverOf(s.songId), () => []).add(s);
      }

      if (byServer.isEmpty) {
        Log.trace("no unsubmitted scrobbles");
      }

      for (final entry in byServer.entries) {
        final serverId = entry.key;
        final crossonic = serverId != null
            ? _auth.featuresFor(serverId).isCrossonic
            : _auth.serverFeatures.value.isCrossonic;
        final scrobbles = entry.value.where((s) {
          if (crossonic) {
            return s.listenDurationMs >= 1000;
          }
          final songDurationMs = s.songDurationMs;
          return (songDurationMs != null && s.listenDurationMs >= 10000) ||
              s.listenDurationMs >= const Duration(minutes: 4).inMilliseconds ||
              (songDurationMs != null &&
                  s.listenDurationMs >= songDurationMs / 2);
        }).toList();
        if (scrobbles.isEmpty) continue;

        Log.debug(
          "submitting ${scrobbles.length} unsubmitted scrobbles for server $serverId",
        );
        final con = serverId != null
            ? _auth.connectionFor(serverId)
            : _auth.con;
        final result = await _subsonic.scrobble(
          con,
          scrobbles.map(
            (s) => (
              songId: scopeRawId(s.songId),
              time: s.startTime,
              listenDuration: Duration(milliseconds: s.listenDurationMs),
            ),
          ),
          true,
          crossonic,
        );
        if (result is Err) {
          if (result.error is ConnectionException) {
            return;
          }
          bool success = false;
          for (var s in scrobbles) {
            final r = await _subsonic.scrobble(
              con,
              [
                (
                  songId: scopeRawId(s.songId),
                  time: s.startTime,
                  listenDuration: Duration(milliseconds: s.listenDurationMs),
                ),
              ],
              true,
              crossonic,
            );
            if (r is Ok) {
              success = true;
            } else {
              Log.error("Failed to upload scrobble: $s", e: (r as Err).error);
            }
          }
          if (!success) {
            Log.error("Scrobble upload unsuccessful, aborting...");
            return;
          }
        }
      }

      Log.trace("deleting scrobbles in db (except current)");
      await _db.managers.scrobbleTable
          .filter(
            (f) => (f.songId(_current?.songId) & f.startTime(_current?.time))
                .not(),
          )
          .delete();
    } finally {
      _submitting = false;
    }
  }

  Future<void> _updateCurrent() async {
    if (_current == null) return;
    if (_playingSince != null) {
      final difference = DateTime.now().difference(_playingSince!);
      _current!.listenDuration += difference;
      Log.trace(
        "Added $difference to current listen duration, new value: ${_current!.listenDuration}",
      );
    }
    _playingSince = _playing ? DateTime.now() : null;
    Log.trace(
      "Storing current state in db: songId: ${_current!.songId}, startTime: ${_current!.time}, ${_current!.listenDuration}, songDuration: ${_current!.songDuration}",
    );
    await _db.managers.scrobbleTable.create(
      (o) => o(
        songId: _current!.songId,
        startTime: _current!.time,
        listenDurationMs: _current!.listenDuration.inMilliseconds,
        songDurationMs: Value(_current!.songDuration?.inMilliseconds),
      ),
      mode: InsertMode.replace,
    );
  }

  void _onAuthChanged() async {
    if (_auth.isAuthenticated) {
      Log.trace("authenticated, trying to submit scrobbles");
      await _submitScrobbles();
      return;
    }
    Log.trace("unauthenticated, clearing local scrobble data");
    _current = null;
  }

  void dispose() {
    _storeCurrentTimer?.cancel();
    _auth.removeListener(_onAuthChanged);
  }
}
