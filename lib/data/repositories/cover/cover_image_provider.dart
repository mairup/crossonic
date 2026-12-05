/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:crossonic/data/repositories/cover/cover_connectivity.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

class CoverImageProvider extends ImageProvider<CoverImageProvider> {
  final CoverRepository _repository;
  final String coverId;

  // side length of the cover file requested from the server
  final int resolution;

  // side length in pixels the shorter image edge is decoded to, null keeps
  // the file resolution
  final int? targetSize;

  // the cover's content generation when this provider was built. Part of the
  // equality: when putCover replaces the bytes behind [coverId] the repository
  // bumps the generation, and a rebuilt tile resolves a provider that differs
  // from the one on screen, so Flutter's Image re-loads instead of keeping the
  // stale decoded frame.
  final int generation;

  const CoverImageProvider(
    this._repository, {
    required this.coverId,
    required this.resolution,
    this.targetSize,
    this.generation = 0,
  });

  // image cache keys that have been loaded per cover id, so all cached
  // variants of a cover can be evicted when the cover changes
  static final Map<String, Set<CoverImageProvider>> _loadedKeys = {};
  static const _minPruneThreshold = 256;
  static int _pruneThreshold = _minPruneThreshold;

  // entries the image cache has dropped since are removed once the map has
  // doubled, so the cost stays amortized constant per load
  static void _pruneLoadedKeys() {
    if (_loadedKeys.length <= _pruneThreshold) return;
    final cache = PaintingBinding.instance.imageCache;
    _loadedKeys.removeWhere((_, keys) {
      keys.removeWhere((key) => !cache.statusForKey(key).tracked);
      return keys.isEmpty;
    });
    _pruneThreshold = max(_minPruneThreshold, _loadedKeys.length * 2);
  }

  static void evictCover(String coverId) {
    final keys = _loadedKeys.remove(coverId);
    if (keys == null) return;
    for (final key in keys) {
      PaintingBinding.instance.imageCache.evict(key);
    }
  }

  @override
  Future<CoverImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  ImageStreamCompleter loadImage(
    CoverImageProvider key,
    ImageDecoderCallback decode,
  ) {
    _pruneLoadedKeys();
    (_loadedKeys[coverId] ??= {}).add(key);
    return _CoverImageStreamCompleter(
      provider: this,
      decode: decode,
      bus: _repository.retryBus,
    );
  }

  Future<ui.ImmutableBuffer> _loadBuffer() async {
    if (_repository.persistBytesInRow) {
      // web has no file to read: the bytes live in the cache row. fromFilePath
      // is also unavailable outside the VM.
      final bytes = await _repository.loadCoverBytes(coverId, resolution);
      if (bytes == null) throw StateError("no cover bytes for $coverId");
      return ui.ImmutableBuffer.fromUint8List(bytes);
    }
    final file = await _repository.loadCoverFile(coverId, resolution);
    return ui.ImmutableBuffer.fromFilePath(file.path);
  }

  ui.TargetImageSize _decodeSize(int intrinsicWidth, int intrinsicHeight) {
    final shorterSide = min(intrinsicWidth, intrinsicHeight);
    if (shorterSide <= targetSize!) {
      return ui.TargetImageSize(width: intrinsicWidth, height: intrinsicHeight);
    }
    final scale = targetSize! / shorterSide;
    return ui.TargetImageSize(
      width: (intrinsicWidth * scale).round(),
      height: (intrinsicHeight * scale).round(),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is CoverImageProvider &&
        other.coverId == coverId &&
        other.resolution == resolution &&
        other.targetSize == targetSize &&
        other.generation == generation;
  }

  @override
  int get hashCode => Object.hash(coverId, resolution, targetSize, generation);

  @override
  String toString() =>
      "CoverImageProvider($coverId, resolution: $resolution, targetSize: $targetSize, generation: $generation)";
}

// Covers are single-frame and should retry when the network returns, which
// neither of flutter's stock completers does: OneFrame drops the error
// listener, MultiFrame has no retry hook.
class _CoverImageStreamCompleter extends ImageStreamCompleter {
  final CoverImageProvider _provider;
  final ImageDecoderCallback _decode;
  final CoverRetryBus _bus;

  // Unique per-completer token so two widgets showing the same cover never
  // clobber or unregister each other's retry registration.
  final Object _busKey = Object();
  bool _loading = false;
  bool _disposed = false;

  _CoverImageStreamCompleter({
    required CoverImageProvider provider,
    required ImageDecoderCallback decode,
    required CoverRetryBus bus,
  }) : _provider = provider,
       // ignore: prefer_initializing_formals
       _decode = decode,
       // ignore: prefer_initializing_formals
       _bus = bus {
    debugLabel = "cover ${provider.coverId}@${provider.resolution}";
    _load();
  }

  Future<void> _load() async {
    if (_loading || _disposed) return;
    _loading = true;
    try {
      final buffer = await _provider._loadBuffer();
      if (_disposed) {
        buffer.dispose();
        return;
      }
      final codec = await _decode(
        buffer,
        getTargetSize: _provider.targetSize != null
            ? _provider._decodeSize
            : null,
      );
      if (_disposed) {
        codec.dispose();
        return;
      }
      try {
        final frame = await codec.getNextFrame();
        if (_disposed) {
          frame.image.dispose();
          return;
        }
        setImage(
          ImageInfo(image: frame.image, scale: 1.0, debugLabel: debugLabel),
        );
      } finally {
        codec.dispose();
      }
      // only a load that actually succeeded proves the bus entry is stale
      _bus.unregister(_busKey);
    } on Object catch (e, st) {
      if (_disposed) return;
      // the widget has no listener yet, so report here and let it show its
      // placeholder; the completer stays so a reconnect can try again
      reportError(exception: e, stack: st, silent: true);
      if (!_disposed) {
        _bus.register(_busKey, _retry);
      }
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(_provider);
      });
    } finally {
      _loading = false;
    }
  }

  void _retry() {
    if (_disposed) return;
    // the Image's frame handler clears its last error on a new frame, so no
    // rebuild is needed to swap the placeholder for the cover
    _load();
  }

  @override
  void onDisposed() {
    _disposed = true;
    _bus.unregister(_busKey);
    super.onDisposed();
  }
}
