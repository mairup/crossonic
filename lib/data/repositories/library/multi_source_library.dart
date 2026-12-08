/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/linking/match_key.dart';
import 'package:crossonic/data/repositories/linking/song_authority.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';

/// One source that failed during a merged read, with the error it failed
/// with. A dead server is reported here, never thrown to the caller.
typedef SourceFailure = ({String serverId, Object error});

/// The outcome of a merged read: the deduplicated [items] across every
/// source plus the [failures] of the sources that could not be reached.
typedef MultiSourceResult<T> = ({
  List<T> items,
  List<SourceFailure> failures,
});

/// Reads the library as ONE view over the local source and every
/// authenticated server, so home and list reads do not depend on a browsing
/// source picker or on the active server being reachable.
///
/// The source set is the auth registry filtered to the local source (always)
/// plus every authenticated non-local server, ordered local first and then
/// registry order. Logged-out servers contribute nothing and are never
/// contacted.
///
/// Every returned item keeps the source-scoped id (`serverId:raw`) of the
/// winning copy, so playback, downloads, star toggles and detail pages keep
/// working through the existing scoped-id paths. Duplicates are collapsed:
/// songs by [computeMatchKey] (the same helper the scanner and the sync
/// writer use), albums by normalized album artist + normalized name with a
/// year check when both sides carry a year, artists by normalized name. The
/// local copy wins, then registry order.
class MultiSourceLibrary {
  final AuthRepository _auth;
  final SubsonicRepository _subsonic;

  /// The metadata authority for merged song lists: a synced (linked) local
  /// row yields to the server row that owns it, so the star state, playlist
  /// slots and server metadata of a cached song render from the server view.
  /// Null keeps the plain local-wins merge (tests, and the pre-authority
  /// behaviour).
  final SongAuthority? _authority;

  /// The per-leg budget for merged reads: the connect+response time one
  /// source is allowed before the read gives up on it and merges everything
  /// else. Independent of the general HTTP client timeout, so one dead
  /// server cannot stall the home for the full 15 s.
  final Duration legBudget;

  /// How long an "unreachable" verdict is cached per source, so consecutive
  /// section loads in one home load do not each pay the full budget against
  /// the same dead host. Cleared on a successful read, on expiry, and by
  /// [clearUnreachableVerdicts] when a resume or refresh gesture retries
  /// every source.
  final Duration unreachableCooldown;

  /// serverId -> the cached unreachable verdict, set when a leg misses
  /// [legBudget] with a [TimeoutException].
  final Map<String, _UnreachableVerdict> _unreachable = {};

  MultiSourceLibrary({
    required AuthRepository authRepository,
    required SubsonicRepository subsonicRepository,
    SongAuthority? songAuthority,
    this.legBudget = SubsonicRepository.serverLegBudget,
    this.unreachableCooldown = const Duration(seconds: 45),
  }) : _auth = authRepository,
       _subsonic = subsonicRepository,
       _authority = songAuthority;

  /// Clears every cached unreachable verdict: the next read retries the
  /// source instead of skipping it. The pull-to-refresh gesture and the
  /// resume hook call this, so a gesture always retries every source.
  void clearUnreachableVerdicts() => _unreachable.clear();

  /// The sources a merged read fans out over: the local source first (it is
  /// always displayed and never filtered out), then every authenticated
  /// non-local server in registry order.
  List<ServerConfig> _sources() {
    final local = <ServerConfig>[];
    final remote = <ServerConfig>[];
    for (final server in _auth.servers) {
      if (server.isLocal || server.id == AuthRepository.localServerId) {
        local.add(server);
      } else if (_auth.isServerAuthenticated(server.id)) {
        remote.add(server);
      }
    }
    return [...local, ...remote];
  }

  /// The starred songs of every source, merged into one list.
  ///
  /// A song appears when ANY source stars it — the star state is the OR of
  /// the copies — and the row is the winning copy's, local first.
  Future<MultiSourceResult<Song>> starredSongs({int? limit}) async {
    final legs = await _fanOut<Song>((serverId) async {
      final result = await _subsonic.getStarredSongs(serverId: serverId);
      return switch (result) {
        Err(:final error) => _Failure(error),
        Ok(:final value) => _Items(value.toList()),
      };
    });
    var items = _mergeSongs(legs);
    items = await _resolveAuthority(items);
    if (limit != null && items.length > limit) {
      items = items.sublist(0, limit);
    }
    return (items: items, failures: _failuresOf(legs));
  }

  /// The starred artists of every source, merged by normalized name: an
  /// artist appears when ANY source stars it, and the row is the winning
  /// copy's, local first.
  Future<MultiSourceResult<Artist>> starredArtists({int? limit}) async {
    final legs = await _fanOut<Artist>((serverId) async {
      final result = await _subsonic.getStarredArtists(serverId: serverId);
      return switch (result) {
        Err(:final error) => _Failure(error),
        Ok(:final value) => _Items(value.toList()),
      };
    });
    var items = _mergeArtists(legs);
    if (limit != null && items.length > limit) {
      items = items.sublist(0, limit);
    }
    return (items: items, failures: _failuresOf(legs));
  }

  /// [count] random songs across every source, drawn with ONE seed so the
  /// section is stable for a given seed. A null seed is passed through: the
  /// sources then draw their own random (the local source falls back to its
  /// default seed), which is what the home did before the merged reads.
  ///
  /// Paging asks each source for `offset + count` items from its start,
  /// merges, deduplicates and only then slices — the same stable-page
  /// contract as [albums], so consecutive pages never repeat rows.
  Future<MultiSourceResult<Song>> randomSongs({
    required int count,
    String? seed,
    int offset = 0,
  }) async {
    final legs = await _fanOut<Song>((serverId) async {
      final result = await _subsonic.getRandomSongs(
        count: offset + count,
        seed: seed,
        serverId: serverId,
      );
      return switch (result) {
        Err(:final error) => _Failure(error),
        Ok(:final value) => _Items(value.toList()),
      };
    });
    final merged = await _resolveAuthority(_mergeSongs(legs));
    final page = merged.skip(offset).take(count).toList();
    return (items: page, failures: _failuresOf(legs));
  }

  /// The album list of [type] across every source.
  ///
  /// Paging asks each source for `offset + size` items, merges, deduplicates
  /// and only then slices — a page is never taken from one source alone, so
  /// pages stay stable and free of duplicate rows.
  Future<MultiSourceResult<Album>> albums({
    required AlbumListType type,
    String? seed,
    required int size,
    int offset = 0,
  }) async {
    final legs = await _fanOut<Album>((serverId) async {
      final result = await _subsonic.getAlbumList(
        type,
        size: offset + size,
        offset: 0,
        seed: seed,
        serverId: serverId,
      );
      return switch (result) {
        Err(:final error) => _Failure(error),
        Ok(:final value) => _Items(value.toList()),
      };
    });
    final merged = _mergeAlbums(legs);
    final page = merged.skip(offset).take(size).toList();
    return (items: page, failures: _failuresOf(legs));
  }

  /// The artists of every source, merged by normalized name.
  Future<MultiSourceResult<Artist>> artists({int? limit}) async {
    final legs = await _fanOut<Artist>((serverId) async {
      final result = await _subsonic.getArtists(serverId: serverId);
      return switch (result) {
        Err(:final error) => _Failure(error),
        Ok(:final value) => _Items(value.toList()),
      };
    });
    var items = _mergeArtists(legs);
    if (limit != null && items.length > limit) {
      items = items.sublist(0, limit);
    }
    return (items: items, failures: _failuresOf(legs));
  }

  /// Runs [read] over every source CONCURRENTLY, recording failures instead
  /// of throwing. [Future.wait] keeps the legs in source order (local
  /// first), so the merge applies the local-wins rule deterministically no
  /// matter which leg settles first. Each leg is bounded by [legBudget]: a
  /// source that misses the budget is a failure for that read, and the
  /// merged result returns everything else.
  Future<List<_Leg<T>>> _fanOut<T>(
    Future<_LegOutcome<T>> Function(String serverId) read,
  ) async {
    return Future.wait([
      for (final server in _sources()) _readLeg(server, read),
    ]);
  }

  /// One source leg: the cached-unreachable shortcut, the budgeted read and
  /// the verdict bookkeeping. Never throws — a failing source stays a
  /// failure leg, exactly as the sequential fan-out recorded it.
  Future<_Leg<T>> _readLeg<T>(
    ServerConfig server,
    Future<_LegOutcome<T>> Function(String serverId) read,
  ) async {
    final verdict = _unreachable[server.id];
    if (verdict != null) {
      if (verdict.until.isAfter(DateTime.now())) {
        // within the cooldown: report the cached verdict without paying the
        // budget against the same dead host again
        return (server: server, items: <T>[], error: verdict.error);
      }
      _unreachable.remove(server.id);
    }
    try {
      final outcome = await read(server.id).timeout(legBudget);
      switch (outcome) {
        case _Failure(:final error):
          Log.debug(
            "multi-source read failed for ${server.id}",
            e: error,
            tag: "MultiSourceLibrary",
          );
          return (server: server, items: <T>[], error: error);
        case _Items(:final items):
          // a successful read clears any stale unreachable verdict
          _unreachable.remove(server.id);
          return (server: server, items: items, error: null);
      }
    } on TimeoutException {
      // the source missed the budget: cache the verdict for the cooldown so
      // the next section load in this home load skips it instead of paying
      // the full budget again
      final error = TimeoutException(
        "source ${server.id} missed the ${legBudget.inMilliseconds} ms leg budget",
      );
      _unreachable[server.id] = _UnreachableVerdict(
        until: DateTime.now().add(unreachableCooldown),
        error: error,
      );
      Log.debug(
        "multi-source read timed out for ${server.id}",
        e: error,
        tag: "MultiSourceLibrary",
      );
      return (server: server, items: <T>[], error: error);
    } catch (e, st) {
      Log.debug(
        "multi-source read threw for ${server.id}",
        e: e,
        st: st,
        tag: "MultiSourceLibrary",
      );
      return (server: server, items: <T>[], error: e);
    }
  }

  List<SourceFailure> _failuresOf<T>(List<_Leg<T>> legs) => [
    for (final leg in legs)
      if (leg.error != null) (serverId: leg.server.id, error: leg.error!),
  ];

  /// The metadata-authority pass over a merged song list: a synced (linked)
  /// local row yields to the server row that owns it. Without an authority
  /// (tests) the plain local-wins merge stands.
  Future<List<Song>> _resolveAuthority(List<Song> items) async {
    final authority = _authority;
    if (authority == null || items.isEmpty) return items;
    return authority.resolve(items);
  }

  /// Merges per-source song legs: dedupe by match key, local copy wins, then
  /// registry order; round-robin interleave keeps every source's own order.
  List<Song> _mergeSongs(List<_Leg<Song>> legs) {
    final winners = <String, Song>{};
    final perSource = <List<Song>>[];
    for (final leg in legs) {
      final sourceWinners = <Song>[];
      for (final item in leg.items) {
        final key = _songKey(item);
        if (winners.putIfAbsent(key, () => item) == item) {
          sourceWinners.add(item);
        }
      }
      perSource.add(sourceWinners);
    }
    return _roundRobin(perSource);
  }

  /// Merges per-source album legs: identity is normalized album artist +
  /// normalized album name, split only when both sides carry a year and the
  /// years differ; local copy wins, then registry order.
  List<Album> _mergeAlbums(List<_Leg<Album>> legs) {
    // base key -> years already accepted for it, so a year-less copy and a
    // copy carrying a year stay one album while two different years split.
    final accepted = <String, List<int?>>{};
    final perSource = <List<Album>>[];
    for (final leg in legs) {
      final sourceWinners = <Album>[];
      for (final item in leg.items) {
        final base = _albumBaseKey(item);
        final year = item.releaseDate?.year ?? item.originalDate?.year;
        final years = accepted.putIfAbsent(base, () => <int?>[]);
        final isDuplicate = years.any(
          (acceptedYear) =>
              acceptedYear == null || year == null || acceptedYear == year,
        );
        if (isDuplicate) continue;
        years.add(year);
        sourceWinners.add(item);
      }
      perSource.add(sourceWinners);
    }
    return _roundRobin(perSource);
  }

  /// Merges per-source artist legs: identity is the normalized name; local
  /// copy wins, then registry order.
  List<Artist> _mergeArtists(List<_Leg<Artist>> legs) {
    final winners = <String, Artist>{};
    final perSource = <List<Artist>>[];
    for (final leg in legs) {
      final sourceWinners = <Artist>[];
      for (final item in leg.items) {
        final key = normalizeMatchComponent(item.name);
        if (winners.putIfAbsent(key, () => item) == item) {
          sourceWinners.add(item);
        }
      }
      perSource.add(sourceWinners);
    }
    return _roundRobin(perSource);
  }

  String _songKey(Song song) => computeMatchKey(
    artist: song.displayArtist,
    album: song.album?.name,
    title: song.title,
    durationMs: song.duration?.inMilliseconds,
  );

  String _albumBaseKey(Album album) =>
      '${normalizeMatchComponent(album.displayArtist)}\u0001'
      '${normalizeMatchComponent(album.name)}';

  /// Round-robin interleave: one item per source per round, so each source
  /// keeps its own order while no source floods the top of the list. The
  /// display models carry no sort field of their own (no created/scannedAt,
  /// no play count), so round-robin is the interleave for these reads.
  List<T> _roundRobin<T>(List<List<T>> perSource) {
    final out = <T>[];
    final longest = perSource.fold(
      0,
      (max, list) => list.length > max ? list.length : max,
    );
    for (var round = 0; round < longest; round++) {
      for (final list in perSource) {
        if (round < list.length) out.add(list[round]);
      }
    }
    return out;
  }
}

/// One source leg of a fan-out: its items, or the error it failed with.
typedef _Leg<T> = ({ServerConfig server, List<T> items, Object? error});

/// A cached "this source is unreachable" verdict: until [until], reads skip
/// the source and report [error] without paying the leg budget again.
class _UnreachableVerdict {
  _UnreachableVerdict({required this.until, required this.error});
  final DateTime until;
  final Object error;
}

/// Internal outcome of one source leg.
sealed class _LegOutcome<T> {}

final class _Items<T> extends _LegOutcome<T> {
  _Items(this.items);
  final List<T> items;
}

final class _Failure<T> extends _LegOutcome<T> {
  _Failure(this.error);
  final Object error;
}