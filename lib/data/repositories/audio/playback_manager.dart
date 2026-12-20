/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:background_downloader/background_downloader.dart';
import 'package:crossonic/data/repositories/audio/casting/device.dart';
import 'package:crossonic/data/repositories/audio/casting/device_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/players/android_player.dart';
import 'package:crossonic/data/repositories/audio/players/local_song_source.dart';
import 'package:crossonic/data/repositories/audio/players/sonos_player.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/prefetch/queue_prefetcher.dart';
import 'package:crossonic/data/repositories/settings/replay_gain.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/data/repositories/settings/transcoding.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/media_integration/media_integration.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/methodchannel/method_channel_service.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/utils/throttle.dart';
import 'package:flutter/foundation.dart';

class PlaybackManager {
  final AuthRepository _auth;
  final SettingsRepository _settings;
  final SubsonicRepository _subsonic;
  final MethodChannelService _methodChannel;
  final FavoritesRepository _favorites;

  final PlayerManager _player;

  PlayerManager get player => _player;

  final QueueManager _queue;

  QueueManager get queue => _queue;

  final DeviceManager _deviceManager;

  DeviceManager get deviceManager => _deviceManager;

  (TranscodingCodec, int) _transcoding;

  final MediaIntegration _integration;

  final QueuePrefetcher _prefetcher;

  final LocalSongSource? _localSource;

  PlaybackManager({
    required QueueManager queueManager,
    required PlayerManager playerManager,
    required this._deviceManager,
    required AuthRepository authRepository,
    required SettingsRepository settingsRepository,
    required SubsonicRepository subsonicRepository,
    required FavoritesRepository favoritesRepository,
    required this._integration,
    required this._methodChannel,
    required QueuePrefetcher queuePrefetcher,
    LocalSongSource? localSource,
  }) : _queue = queueManager,
       _player = playerManager,
       _auth = authRepository,
       _settings = settingsRepository,
       _subsonic = subsonicRepository,
       _favorites = favoritesRepository,
       // ignore: prefer_initializing_formals
       _localSource = localSource,
       _transcoding = (
         settingsRepository.transcoding.codec,
         settingsRepository.transcoding.maxBitRate,
       ),
       _prefetcher = queuePrefetcher {
    _auth.addListener(_onAuthChanged);
    _onAuthChanged();

    _queue.currentAndNext.listen(_onCurrentOrNextChanged);

    _settings.transcoding.addListener(_onTranscodingChanged);
    _settings.replayGain.addListener(_applyReplayGain);
    _settings.prefetch.addListener(_refreshPrefetchState);

    _prefetcher.songCached.listen(_onSongCached);
    _prefetcher.songRemovedFromCache.listen(_onSongRemovedFromCache);
    _refreshPrefetchState();

    _integration.ensureInitialized(
      onPlay: _player.play,
      onPause: _player.pause,
      onLoopChanged: _queue.setLoop,
      onPlayNext: playNext,
      onPlayPrev: playPrev,
      onSeek: _player.seek,
      onStop: _player.stop,
      onFavoriteToggled: _onFavoriteToggled,
      onVolumeChanged: (volume) async => _player.volumeLinear = volume,
      onVolumeUp: () async => _stepVolume(_volumeKeyStep),
      onVolumeDown: () async => _stepVolume(-_volumeKeyStep),
    );

    _favorites.addListener(_onFavoritesChanged);

    _queue.looping.listen((loop) {
      _integration.updateLoop(loop);
    });

    _queue.current.listen((current) {
      _applyReplayGain();
      _integration.updateMedia(
        current,
        current != null
            ? _subsonic.getCoverUri(
                current.coverId,
                constantSalt: true,
                size: 512,
              )
            : null,
      );
      _updateNotificationFavorite();
    });

    _player.advance.listen((_) async {
      final unplayable = _unplayableNextSongId;
      _unplayableNextSongId = null;
      if (unplayable != null &&
          _queue.currentAndNext.value.next?.id == unplayable) {
        await _playNextAvailable();
        return;
      }
      await _queue.advance();
    });

    _player.positionUpdateStream.listen((pos) {
      _integration.updatePosition(pos);
    });

    PlaybackStatus previousPlaybackStatus = PlaybackStatus.stopped;
    _player.playbackStatus.listen((status) async {
      if (status == previousPlaybackStatus) return;
      previousPlaybackStatus = status;
      if (status == PlaybackStatus.stopped) {
        await _queue.clear();
      }
      _integration.updatePlaybackState(status);
    });

    _player.restartPlayback.listen(
      (pos) => _restartPlayback(
        pos,
        play: _player.playbackStatus.value == PlaybackStatus.playing,
      ),
    );

    _player.unplayableMedia.listen(_onUnplayableMedia);
  }

  static const double _volumeKeyStep = 0.03;

  final StreamController<void> _volumeKeyEvents = StreamController.broadcast();

  Stream<void> get volumeKeyEvents => _volumeKeyEvents.stream;

  Throttle1<double>? _volumeKeyThrottle;
  double? _volumeKeyTarget;
  Timer? _volumeKeyResync;

  void _stepVolume(double delta) {
    _volumeKeyThrottle ??= Throttle1(
      action: (v) => _player.volumeCubic = v,
      delay: const Duration(milliseconds: 150),
      leading: true,
      trailing: true,
    );
    _volumeKeyTarget = ((_volumeKeyTarget ?? _player.volumeCubic) + delta)
        .clamp(0.0, 1.0);
    _volumeKeyThrottle!.call(_volumeKeyTarget!);
    _volumeKeyEvents.add(null);

    _volumeKeyResync?.cancel();
    _volumeKeyResync = Timer(
      const Duration(milliseconds: 500),
      () => _volumeKeyTarget = null,
    );
  }

  Future<void> changeDevice(Device device) async {
    final player = await deviceManager.createPlayerFromDevice(device);

    _player.cancelPlayerStreams();

    final play = _player.playbackStatus.value == PlaybackStatus.playing;
    final pos = _player.position;

    try {
      if (!kIsWeb && Platform.isAndroid) {
        if (player is AudioPlayerAndroid || player == null) {
          Log.debug("enabling android player");
          await _methodChannel.invokeMethod("setPlayerEnabled", {
            "enabled": true,
          });
        } else {
          Log.debug("disabling android player");
          await _methodChannel.invokeMethod("setPlayerEnabled", {
            "enabled": false,
          });
        }

        await _methodChannel.invokeMethod("setInterceptVolumeKeys", {
          "enabled": player is SonosPlayer,
        });
      }

      await _player.changePlayer(player);
      await _configurePlayerServerURL(_queue.current.value?.id);

      final next = _queue.currentAndNext.value.next;
      if (_queue.current.value != null) {
        await _player.setCurrent(_queue.current.value!, next: next, pos: pos);
      }
    } finally {
      _player.connectPlayerStreams();
      await _applyReplayGain();
      _refreshPrefetchState();
    }

    Log.debug("player: $player");

    if (play) {
      await _player.play();
    } else {
      await _player.pause();
    }
  }

  Future<void> playNext() async {
    Log.trace("play next");
    if (!_queue.canAdvance) {
      Log.warn("ignoring play next request because there is no next song");
      return;
    }
    await _queue.skipNext();
  }

  Future<void> playPrev() async {
    Log.trace("play prev");
    if (_player.position.inSeconds > 3 || !_queue.canGoBack) {
      if (!_queue.canGoBack) {
        Log.trace(
          "seeking back to beginning of current song because there is no previous song",
        );
      } else {
        Log.trace(
          "seeking back to beginning of current song because the current position is >3 s into the song: ${_player.position.inSeconds}",
        );
      }
      await _player.seek(Duration.zero);
      return;
    }
    Log.trace("going back one song in the queue");
    await _queue.skipPrev();
  }

  /// The favorite state the media notification was last told. It is only
  /// re-sent when it changes, so a change on another song does not rebuild the
  /// notification for nothing.
  bool? _notifiedFavorite;

  void _updateNotificationFavorite() {
    final current = _queue.current.value;
    final favorite =
        current != null && _favorites.isFavorite(FavoriteType.song, current.id);
    if (_notifiedFavorite == favorite) return;
    _notifiedFavorite = favorite;
    _integration.updateFavorite(favorite);
  }

  void _onFavoritesChanged() {
    _updateNotificationFavorite();
  }

  /// Toggles the favorite state of the current song for the favorite action of
  /// the media notification. The repository notifies its listeners, so an open
  /// now playing page picks the change up exactly like a press of its own
  /// favorite button while the notification follows through
  /// [_onFavoritesChanged].
  Future<void> _onFavoriteToggled() async {
    final current = _queue.current.value;
    if (current == null) return;
    final favorite = !_favorites.isFavorite(FavoriteType.song, current.id);
    Log.debug(
      "setting favorite state of ${current.id} to $favorite from the media notification",
    );
    final result = await _favorites.setFavorite(
      FavoriteType.song,
      current.id,
      favorite,
    );
    switch (result) {
      case Ok():
        break;
      case Err():
        Log.warn(
          "failed to set favorite state of ${current.id} to $favorite: ${result.error}",
        );
    }
  }

  Future<void> _onCurrentOrNextChanged(
    ({Song? current, Song? next, bool currentChanged, bool fromAdvance}) event,
  ) async {
    if (event.current == null) {
      Log.trace("current song changed to null, calling stop...");
      await _player.stop();
      return;
    }
    if (event.currentChanged) {
      Log.trace(
        "current song changed: ${event.current?.id}, from advance: ${event.fromAdvance}",
      );
    }

    if (event.currentChanged && !event.fromAdvance) {
      await _player.setCurrent(event.current!, next: event.next);
    } else {
      Log.trace("next song changed: ${event.next?.id}");
      await _configurePlayerServerURL(event.next?.id);
      await _player.setNext(event.next);
    }
  }

  /// The queue entry the player reported it cannot open. Offline that is a song
  /// that is not downloaded while the server is unreachable: the queue must not
  /// advance onto it when the current song ends.
  String? _unplayableNextSongId;

  /// Keeps the queue from advancing onto an entry the player cannot open.
  ///
  /// The player is handed no next entry in that case, because with gapless
  /// playback it would try to open the unavailable one and then neither advance
  /// nor complete at the end of the current song, which leaves playback waiting
  /// for a media that never starts.
  Future<void> _onUnplayableMedia(Song song) async {
    final current = _queue.current.value;
    if (current != null && current.id == song.id) {
      // The player failed on the queue entry it is on: it advanced to an entry
      // it cannot open (the load failed after the finite retries). Skip that
      // entry and start the next one the player can play.
      Log.warn("current queue entry ${song.id} is not available, skipping it");
      await _playNextAvailable();
      return;
    }
    if (_queue.currentAndNext.value.next?.id != song.id) return;
    Log.warn(
      "next song ${song.id} is not available, continuing with the next "
      "playable queue entry after ${_queue.current.value?.id}",
    );
    _unplayableNextSongId = song.id;
    await _player.setNext(null);
  }

  /// Starts the first queue entry behind the current song that can be played
  /// from local storage, skipping the entries that cannot. Advancing off the end
  /// of the queue instead stops playback like a finished queue does.
  Future<void> _playNextAvailable() async {
    // A looping queue wraps around to the same entry again, so the loop is
    // bounded by its length rather than by the queue reaching its end.
    final limit = _queue.length + _queue.priorityLength + 1;
    for (var step = 0; step < limit; step++) {
      await _queue.advance();
      final current = _queue.current.value;
      if (current == null) return;
      if (!_player.canPlayLocally(current)) {
        Log.warn("skipping unavailable queue entry ${current.id}");
        continue;
      }
      Log.warn("playing available queue entry ${current.id}");
      _player.playOnNextMediaChange();
      await _player.setCurrent(current, next: _queue.currentAndNext.value.next);
      return;
    }
    Log.warn("no queue entry behind the current one is available locally");
  }

  bool? _wasAuthenticated;

  Future<void> _onAuthChanged() async {
    if (_auth.hasAuthenticatedServer) {
      // configure the stream URL before restoring the queue: queue.init
      // replays the persisted current song into the player, which would
      // otherwise construct a stream URL from an unconfigured base and,
      // on the web, throw MEDIA_ELEMENT_ERROR: Empty src attribute
      await _configurePlayerServerURL(_queue.current.value?.id);
      if (_wasAuthenticated == false) {
        await _queue.init();
      }
      _wasAuthenticated = true;
      return;
    }
    _wasAuthenticated = false;

    Log.debug("ensuring player is stopped because user logged out");
    await player.stop();

    await _configurePlayerServerURL(_queue.current.value?.id);
  }

  Future<void> _onTranscodingChanged() async {
    if (!_auth.hasAuthenticatedServer) return;
    _transcoding = await _settings.transcoding.activeTranscoding();
    Log.debug(
      "current active transcoding profile: ${_transcoding.$1.name}${_transcoding.$1 != TranscodingCodec.raw ? "${_transcoding.$2} kbps" : ""}",
    );
    await _configurePlayerServerURL(_queue.current.value?.id);
  }

  Future<void> _applyReplayGain() async {
    ReplayGainMode mode = _settings.replayGain.mode;
    final media = _queue.current.value;
    if (mode == ReplayGainMode.disabled || media == null) {
      await _player.applyReplayGain(1);
      return;
    }

    Log.trace("applying replay gain, mode: ${mode.name}");

    double gain = _settings.replayGain.fallbackGain;

    if (mode == ReplayGainMode.auto) {
      mode = ReplayGainMode.track;

      if (media.album != null) {
        bool previousIsSameAlbum = true;
        if (_queue.currentIndex > 0) {
          final previous = (await _queue.getRegularSongs(
            limit: 1,
            offset: _queue.currentIndex - 1,
          )).first;
          previousIsSameAlbum = previous.album?.id == media.album!.id;
        }

        final next = _queue.currentAndNext.value.next;
        bool nextIsSameAlbum =
            next == null || next.album?.id == media.album!.id;

        if (previousIsSameAlbum && nextIsSameAlbum && _queue.length > 1) {
          mode = ReplayGainMode.album;
        }
      }
    }

    if (media.trackGain != null &&
        (mode == ReplayGainMode.track || media.albumGain == null)) {
      gain = media.trackGain!;
    } else if (media.albumGain != null) {
      gain = media.albumGain!;
    } else if (_settings.replayGain.preferServerFallbackGain) {
      gain = media.fallbackGain ?? gain;
      Log.warn(
        "using fallback gain because ${_queue.current.value?.id} has no replay gain metadata",
      );
    }

    double volume = pow(10, gain / 20) as double;
    Log.debug("replay gain of current song: $gain dB -> $volume");

    await _player.applyReplayGain(volume);
  }

  static const Duration _prefetchBufferThreshold = Duration(seconds: 3);

  Timer? _prefetchMonitor;
  Timer? _prefetchThrottleTimer;

  void _refreshPrefetchState() {
    if (_player.supportsFilePlayback && _settings.prefetch.enabled) {
      _prefetcher.enable();
      _startPrefetchMonitor();
    } else {
      _prefetcher.disable();
      _stopPrefetchMonitor();
      _prefetcher.setThrottled(false);
    }
  }

  void _startPrefetchMonitor() {
    _prefetchMonitor ??= Timer.periodic(
      const Duration(seconds: 1),
      (_) => _evaluatePrefetchPressure(),
    );
  }

  void _stopPrefetchMonitor() {
    _prefetchMonitor?.cancel();
    _prefetchMonitor = null;
    _prefetchThrottleTimer?.cancel();
    _prefetchThrottleTimer = null;
  }

  Future<void> _evaluatePrefetchPressure() async {
    final status = _player.playbackStatus.value;
    if (status == PlaybackStatus.stopped ||
        status == PlaybackStatus.paused ||
        _player.playingLocalFile) {
      _unthrottlePrefetch();
      return;
    }

    final buffered = await _player.bufferedPosition;
    final position = _player.position;
    final ahead = buffered - position;

    final duration = _queue.current.value?.duration;
    final fullyBuffered =
        // ignore if duration is unknown
        duration == null ||
        // buffered position might be negative if duration is unknown to native player
        buffered < Duration.zero ||
        buffered >= duration - const Duration(seconds: 1);

    final healthy =
        status != PlaybackStatus.loading &&
        (position < const Duration(seconds: 3) ||
            ahead >= _prefetchBufferThreshold ||
            fullyBuffered);

    if (healthy) {
      _unthrottlePrefetch();
    } else {
      Log.debug(
        "prefetch pressure: status=${status.name} pos=$position "
        "buffered=$buffered ahead=$ahead duration=$duration",
      );
      _prefetchThrottleTimer ??= Timer(const Duration(seconds: 1), () {
        _prefetchThrottleTimer = null;
        _prefetcher.setThrottled(true);
      });
    }
  }

  void _unthrottlePrefetch() {
    _prefetchThrottleTimer?.cancel();
    _prefetchThrottleTimer = null;
    _prefetcher.setThrottled(false);
  }

  void _onSongCached(Song song) {
    if (!_player.supportsFilePlayback) return;
    final next = _queue.currentAndNext.value.next;
    if (next == null || next.id != song.id) return;

    final duration = _queue.current.value?.duration;
    if (duration != null &&
        duration - _player.position <= const Duration(seconds: 10)) {
      return;
    }

    Log.debug("prefetched next song ${next.id} ready, re-setting next");
    _configurePlayerServerURL(next.id);
    _player.setNext(next);
  }

  void _onSongRemovedFromCache(String id) {
    if (!_player.supportsFilePlayback) return;
    final next = _queue.currentAndNext.value.next;
    if (next?.id != id) return;

    Log.debug(
      "prefetched next song $id removed from cache, re-setting next to network url",
    );
    _configurePlayerServerURL(next!.id);
    _player.setNext(next);
  }

  /// The server a song id belongs to: the one namespacing it, or null for an
  /// unscoped id, which is served by the active server.
  String? _serverOf(String? songId) {
    final serverId = songId != null ? scopeServerId(songId) : null;
    return serverId ?? _auth.activeServerId;
  }

  /// The connection a playback URL is signed with: the owning server's, the
  /// active server's for an unscoped id.
  Connection _conFor(String? songId) {
    final serverId = _serverOf(songId);
    return serverId != null ? _auth.connectionFor(serverId) : _auth.con;
  }

  Future<void> _configurePlayerServerURL([String? songId]) async {
    if (_auth.hasAuthenticatedServer) {
      final serverId = _serverOf(songId);
      final support = serverId != null
          ? _subsonic.supportsFor(serverId)
          : _subsonic.supports;
      // resolve the base URL per song so a queue mixing servers signs each
      // song with the connection that owns it, not the one configured last
      await _player.configureServerURL(
        streamUriFor: (song) => _createStreamUri(song.id),
        coverUriFor: (song) => _createCoverUri(song.id),
        supportsTimeOffset: support.transcodeOffset,
        supportsTimeOffsetMs: support.timeOffsetMs,
        format: _transcoding.$1 != TranscodingCodec.serverDefault
            ? _transcoding.$1.name
            : null,
        maxBitRate: _transcoding.$1 != TranscodingCodec.raw
            ? _transcoding.$2
            : null,
        updateCurrentMediaItem: false,
      );
    } else {
      // With no real server authenticated, a local-library song plays from its
      // indexed file: configure the player with that file URI, not a server
      // stream. Real-server songs keep the empty URI they already got.
      await _player.configureServerURL(
        streamUriFor: (song) => _localFileUri(song.id) ?? Uri(),
        coverUriFor: (song) => Uri(),
        supportsTimeOffset: false,
        supportsTimeOffsetMs: false,
        maxBitRate: null,
        format: null,
      );
    }
  }

  /// The file URI of a local-library [songId], or null when the song is not
  /// owned by the local source or has no indexed file.
  Uri? _localFileUri([String? songId]) {
    if (songId == null) return null;
    if (_serverOf(songId) != AuthRepository.localServerId) return null;
    final path = _localSource?.getPath(songId);
    if (path == null) return null;
    return path.startsWith("content://") ? Uri.parse(path) : path.toFileUri();
  }

  Future<void> _restartPlayback(Duration pos, {bool play = true}) async {
    if (_queue.current.value == null) return;
    Log.debug(
      "Restarting playback at position $pos, play after restore: $play",
    );

    final songDuration = _queue.current.value!.duration;

    await _applyReplayGain();

    if (songDuration != null &&
        songDuration - pos < const Duration(seconds: 1)) {
      Log.debug(
        "Target position of restart playback is at end of song, skipping to next song instead",
      );
      await playNext();
      if (play) {
        await _player.play();
      }
      return;
    }

    final next = _queue.currentAndNext.value.next;
    await _player.setCurrent(_queue.current.value!, next: next, pos: pos);

    if (play) {
      await _player.play();
    } else {
      await _player.pause();
    }
  }

  Uri _createStreamUri([String? songId]) {
    final local = _localFileUri(songId);
    if (local != null) return local;
    if (!_auth.hasAuthenticatedServer) return Uri();
    if (_serverOf(songId) == AuthRepository.localServerId) return Uri();
    try {
      final con = _conFor(songId);
      return Uri.parse(
        '${con.baseUri}/rest/stream${Uri(queryParameters: _subsonic.generateQuery(const {}, con.auth))}',
      );
    } on UnauthenticatedException {
      return Uri();
    }
  }

  Uri _createCoverUri([String? songId]) {
    if (!_auth.hasAuthenticatedServer) return Uri();
    if (_serverOf(songId) == AuthRepository.localServerId) return Uri();
    try {
      final con = _conFor(songId);
      return Uri.parse(
        '${con.baseUri}/rest/getCoverArt${Uri(queryParameters: _subsonic.generateQuery(const {}, con.auth))}',
      );
    } on UnauthenticatedException {
      return Uri();
    }
  }
}
