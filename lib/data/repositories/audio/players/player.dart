/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/audio/casting/device.dart';
import 'package:crossonic/data/repositories/audio/casting/local_device.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

enum AudioPlayerEvent { advance, stopped, loading, playing, paused }

abstract class AudioPlayer {
  final LocalSongSource _downloader;

  Device get device => const LocalDevice();

  @protected
  final StreamController<void> restartPlaybackStream =
      StreamController.broadcast();

  Stream<void> get restartPlayback => restartPlaybackStream.stream;

  @protected
  final StreamController<Song> unplayableMediaStream =
      StreamController.broadcast();

  /// Emitted when the player could not open the media of a song at all, e.g. a
  /// queue entry that is not downloaded while the server is unreachable.
  /// Gapless playback opens the next entry before the current one ends, so the
  /// failure is usually reported for a song that is not playing yet.
  Stream<Song> get unplayableMedia => unplayableMediaStream.stream;

  StreamSubscription? _eventStreamSub;

  AudioPlayer({required this._downloader});

  // The base stream/cover URLs are resolved per song, so a queue that mixes
  // songs from several servers signs each one with the connection of the
  // server that owns it. A single mutable base broke a mixed queue: whichever
  // server was configured last signed both the current and the next song.
  Uri Function(Song song)? _streamBase;
  Uri Function(Song song)? _coverBase;

  late bool _supportsTimeOffset;

  @protected
  bool get supportsTimeOffset => _supportsTimeOffset;

  late bool _supportsTimeOffsetMs;

  @protected
  bool get supportsTimeOffsetMs => _supportsTimeOffsetMs;

  int? _maxBitRate;

  @protected
  int? get maxBitRate => _maxBitRate;

  String? _format;

  @protected
  String? get format => _format;

  bool get supportsFilePlayback => false;

  ValueNotifier<Song?> currentSong = ValueNotifier(null);
  ValueNotifier<Song?> nextSong = ValueNotifier(null);

  Future<void> configureServerURL({
    required Uri Function(Song song) streamUriFor,
    required Uri Function(Song song) coverUriFor,
    required bool supportsTimeOffset,
    required bool supportsTimeOffsetMs,
    int? maxBitRate,
    String? format,
    bool updateCurrentMediaItem = false,
  }) async {
    _streamBase = streamUriFor;
    _coverBase = coverUriFor;
    _supportsTimeOffset = supportsTimeOffset;
    _supportsTimeOffsetMs = supportsTimeOffsetMs;
    _maxBitRate = maxBitRate;
    _format = format;
    if (updateCurrentMediaItem && currentSong.value != null) {
      await setCurrent(
        currentSong.value!,
        next: nextSong.value,
        pos: await position,
      );
    } else if (nextSong.value != null) {
      await setNext(nextSong.value);
    }
  }

  final BehaviorSubject<AudioPlayerEvent> eventStream = BehaviorSubject.seeded(
    AudioPlayerEvent.stopped,
  );

  @protected
  final StreamController<Duration> positionDiscontinuity =
      StreamController.broadcast();

  Stream<Duration> get positionDiscontinuityStream =>
      positionDiscontinuity.stream;

  Future<Duration> get position;

  Future<Duration> get bufferedPosition;

  Future<double> get volume;

  Future<void> setVolume(double volume);

  Future<void> applyReplayGain(double replayGain);

  Future<void> setCurrent(
    Song current, {
    required Song? next,
    Duration pos = Duration.zero,
  }) async {
    currentSong.value = current;
    nextSong.value = next;
    _currentIsLocalFile = _isLocalFile(current);
    _nextIsLocalFile = _isLocalFile(next);
    _canSeek = _format == "raw" || _currentIsLocalFile;
  }

  Future<void> setNext(Song? next) async {
    nextSong.value = next;
    _nextIsLocalFile = _isLocalFile(next);
    _nextCanSeek = _format == "raw" || _nextIsLocalFile;
  }

  Future<void> play();

  Future<void> pause();

  Future<void> stop();

  Future<void> seek(Duration pos);

  @protected
  void advance() {
    currentSong.value = nextSong.value;
    nextSong.value = null;
    _canSeek = _nextCanSeek;
    _currentIsLocalFile = _nextIsLocalFile;
    _nextIsLocalFile = false;
    eventStream.add(AudioPlayerEvent.advance);
  }

  bool _canSeek = true;
  bool _nextCanSeek = true;

  @protected
  bool get canSeek => !supportsTimeOffset || _canSeek;

  bool _currentIsLocalFile = false;
  bool _nextIsLocalFile = false;

  bool get playingLocalFile => _currentIsLocalFile;

  bool _isLocalFile(Song? s) =>
      s != null && supportsFilePlayback && _downloader.isDownloaded(s.id);

  /// Whether [song] can be played from local storage, i.e. without asking the
  /// server for it.
  bool canPlayLocally(Song song) => _isLocalFile(song);

  @protected
  Uri? constructStreamUri(Song? s, {Duration? pos}) {
    if (s == null) return null;

    // A downloaded song always plays from its local file, whatever position is
    // requested: the file is fully seekable, so the position is applied by the
    // player itself instead of by the server's time offset. Building a stream
    // URL here because of a non-zero position would make an offline play of a
    // song that is already on disk hit the network and fail.
    if (supportsFilePlayback) {
      final path = _downloader.getPath(s.id);
      if (path != null) {
        return path.startsWith("content://")
            ? Uri.parse(path)
            : path.toFileUri();
      }
    }

    final base = _streamBase?.call(s) ?? Uri();
    final queryParams = {
      "id": [scopeRawId(s.id)],
      if (_format != null) "format": [_format],
      if (_maxBitRate != null) "maxBitRate": [_maxBitRate.toString()],
      if (pos != null && supportsTimeOffsetMs)
        "timeOffsetMs": [pos.inMilliseconds.toString()],
      if (pos != null && !supportsTimeOffsetMs && supportsTimeOffset)
        "timeOffset": [(pos.inMilliseconds / 1000).round().toString()],
      ...base.queryParametersAll,
    };
    return Uri(
      host: base.host,
      path: base.path,
      scheme: base.scheme,
      port: base.port,
      userInfo: base.userInfo,
      fragment: base.fragment.isNotEmpty ? base.fragment : null,
      queryParameters: queryParams,
    );
  }

  @protected
  Uri? constructCoverUri(Song? s) {
    if (s == null) return null;
    final base = _coverBase?.call(s) ?? Uri();
    final queryParams = {
      "id": [scopeRawId(s.coverId)],
      "size": ["512"],
      ...base.queryParametersAll,
    };
    return Uri(
      host: base.host,
      path: base.path,
      scheme: base.scheme,
      port: base.port,
      userInfo: base.userInfo,
      fragment: base.fragment.isNotEmpty ? base.fragment : null,
      queryParameters: queryParams,
    );
  }

  Future<void> dispose() async {
    _eventStreamSub?.cancel();
  }
}
