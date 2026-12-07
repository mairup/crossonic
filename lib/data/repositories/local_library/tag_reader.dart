/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';

/// The tags of a local audio file, normalised across container formats.
class LocalTags {
  final String? title;
  final String? artist;
  final List<String> artists;
  final String? album;
  final String? albumArtist;
  final int? discNumber;
  final int? trackNumber;
  final int? year;
  final String? genre;
  final int? durationMs;
  final int? bitrate;
  final int? sampleRate;
  final Uint8List? cover;

  const LocalTags({
    this.title,
    this.artist,
    this.artists = const [],
    this.album,
    this.albumArtist,
    this.discNumber,
    this.trackNumber,
    this.year,
    this.genre,
    this.durationMs,
    this.bitrate,
    this.sampleRate,
    this.cover,
  });
}

/// Reads [LocalTags] from an audio file.
abstract class TagReader {
  LocalTags read(File file);
}

/// Reads the [LocalTags] of the file at [path]. Top-level (not a method on
/// an instance) so a background isolate can call it without shipping one
/// across the port; the mapping is pure. [wantCover] false skips the
/// embedded-art decode.
LocalTags readLocalTagsFromFile(String path, {bool wantCover = true}) {
  return const AudioMetadataTagReader().readFromFile(
    path,
    wantCover: wantCover,
  );
}

/// A [TagReader] built on `package:audio_metadata_reader`.
///
/// Parser exceptions are allowed to propagate so the caller can record the
/// file as unreadable.
class AudioMetadataTagReader implements TagReader {
  const AudioMetadataTagReader();

  @override
  LocalTags read(File file) => readFromFile(file.path);

  /// Reads from the file at [path]; see [readLocalTagsFromFile].
  LocalTags readFromFile(String path, {bool wantCover = true}) {
    return switch (readAllMetadata(File(path), getImage: wantCover)) {
      final Mp3Metadata mp3 => _fromMp3(mp3),
      final VorbisMetadata vorbis => fromVorbis(vorbis),
      final Mp4Metadata mp4 => fromMp4(mp4),
      final ApeMetadata ape => _fromApe(ape),
      final RiffMetadata riff => _fromRiff(riff),
    };
  }

  static String? _clean(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static List<String> _nonEmpty(Iterable<String?> values) {
    final result = <String>[];
    for (final value in values) {
      final cleaned = _clean(value);
      if (cleaned != null && !result.contains(cleaned)) result.add(cleaned);
    }
    return result;
  }

  static int? _year(DateTime? date) => date?.year;

  static String? _genre(List<String> genres) =>
      genres.isEmpty ? null : _clean(genres.first);

  static Uint8List? _cover(List<Picture> pictures) {
    if (pictures.isEmpty) return null;
    final bytes = pictures.first.bytes;
    return bytes.isEmpty ? null : bytes;
  }

  LocalTags _fromMp3(Mp3Metadata metadata) {
    final artist = _clean(metadata.leadPerformer);
    return LocalTags(
      title: _clean(metadata.songName),
      artist: artist,
      artists: _nonEmpty([artist]),
      album: _clean(metadata.album),
      albumArtist: _clean(metadata.bandOrOrchestra),
      discNumber: metadata.discNumber,
      trackNumber: metadata.trackNumber,
      year: metadata.year,
      genre: _genre(metadata.genres),
      durationMs: metadata.duration?.inMilliseconds,
      bitrate: metadata.bitrate,
      sampleRate: metadata.samplerate,
      cover: _cover(metadata.pictures),
    );
  }

  @visibleForTesting
  LocalTags fromMp4(Mp4Metadata metadata) {
    final artist = _clean(metadata.artist);
    final year = metadata.year;
    final pictureBytes = metadata.picture?.bytes;
    return LocalTags(
      title: _clean(metadata.title),
      artist: artist,
      artists: _nonEmpty([artist]),
      album: _clean(metadata.album),
      discNumber: metadata.discNumber,
      trackNumber: metadata.trackNumber,
      year: _year(year),
      genre: _clean(metadata.genre),
      durationMs: metadata.duration?.inMilliseconds,
      bitrate: metadata.bitrate,
      sampleRate: metadata.sampleRate,
      cover: pictureBytes == null || pictureBytes.isEmpty ? null : pictureBytes,
    );
  }

  @visibleForTesting
  LocalTags fromVorbis(VorbisMetadata metadata) {
    final primaryArtists = _nonEmpty(metadata.artist);
    final artist = primaryArtists.firstOrNull;
    return LocalTags(
      title: _clean(metadata.title.firstOrNull),
      artist: artist,
      artists: _nonEmpty([...metadata.artist, ...metadata.performer]),
      album: _clean(metadata.album.firstOrNull),
      albumArtist: _clean(metadata.albumArtist.firstOrNull),
      discNumber: metadata.discNumber,
      trackNumber: metadata.trackNumber.firstOrNull,
      year: _year(metadata.date.firstOrNull),
      genre: _genre(metadata.genres),
      durationMs: metadata.duration?.inMilliseconds,
      bitrate: metadata.bitrate,
      sampleRate: metadata.sampleRate,
      cover: _cover(metadata.pictures),
    );
  }

  LocalTags _fromApe(ApeMetadata metadata) {
    final artist = _clean(metadata.artist);
    return LocalTags(
      title: _clean(metadata.title),
      artist: artist,
      artists: _nonEmpty([artist, ...metadata.performer]),
      album: _clean(metadata.album),
      albumArtist: _clean(metadata.albumArtist),
      discNumber: metadata.discNumber,
      trackNumber: metadata.trackNumber,
      year: _year(metadata.date),
      genre: _genre(metadata.genres),
      durationMs: metadata.duration?.inMilliseconds,
      bitrate: metadata.bitrate,
      sampleRate: metadata.sampleRate,
      cover: _cover(metadata.pictures),
    );
  }

  LocalTags _fromRiff(RiffMetadata metadata) {
    final artist = _clean(metadata.artist);
    return LocalTags(
      title: _clean(metadata.title),
      artist: artist,
      artists: _nonEmpty([artist]),
      album: _clean(metadata.album),
      trackNumber: metadata.trackNumber,
      year: _year(metadata.year),
      genre: _clean(metadata.genre),
      durationMs: metadata.duration?.inMilliseconds,
      bitrate: metadata.bitrate,
      sampleRate: metadata.samplerate,
      cover: _cover(metadata.pictures),
    );
  }
}
