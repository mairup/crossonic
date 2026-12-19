/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:typed_data';

import 'package:crossonic/data/repositories/local_library/tag_bytes_writer.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

const fixtureRoot = 'test/fixtures/local_library';
const albumDir = 'Test Artist/Second Album (2021)';

const alphaName = '01 - Alpha.mp3';
const betaName = '02 - Beta.ogg';
const gammaName = '03 - Gamma.flac';
const deltaName = '04 - Delta.opus';
const epsilonName = '05 - Epsilon.m4a';

/// Builds the [Song] the writer should embed.
Song makeSong({
  String suffix = '',
  String? contentType,
  String title = 'New Title',
  String displayArtist = 'New Artist',
  List<({String id, String name})> artists = const [
    (id: 'artist-1', name: 'New Album Artist'),
  ],
  ({String id, String name})? album = (id: 'album-1', name: 'New Album'),
  List<String> genres = const ['New Genre'],
  int? trackNr = 7,
  int? discNr = 2,
  Date? releaseDate,
  Date? originalDate,
}) => Song(
  id: 'song-1',
  coverId: '',
  title: title,
  displayArtist: displayArtist,
  artists: artists,
  album: album,
  genres: genres,
  duration: null,
  bpm: null,
  trackNr: trackNr,
  discNr: discNr,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: originalDate,
  releaseDate: releaseDate,
  contentType: contentType,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
  suffix: suffix,
);

void main() {
  late Directory temp;
  late AudioMetadataTagReader reader;

  String fixturePath(String name) => p.join(fixtureRoot, albumDir, name);

  /// Copies fixture [name] into the temp dir and returns the copy.
  File copyFixture(String name) {
    final source = File(fixturePath(name));
    final target = File(p.join(temp.path, name));
    source.copySync(target.path);
    return target;
  }

  void writeTagged(
    File source,
    File destination,
    Song song, {
    String? extension,
    Uint8List? coverBytes,
  }) {
    final tagged = embedSongTagsBytes(
      source.readAsBytesSync(),
      song,
      extension: extension,
      coverBytes: coverBytes,
    );
    destination.writeAsBytesSync(tagged);
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tag_writer_test');
    reader = const AudioMetadataTagReader();
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('writes mp3 tags without touching the source', () {
    final source = copyFixture(alphaName);
    final sourceBytes = source.readAsBytesSync();
    final destination = File(p.join(temp.path, 'out.mp3'));

    writeTagged(
      source,
      destination,
      makeSong(
        suffix: 'mp3',
        releaseDate: Date(year: 2024),
        trackNr: 3,
        discNr: 1,
      ),
    );

    expect(destination.existsSync(), isTrue);
    expect(destination.lengthSync(), isNot(source.lengthSync()));
    expect(source.readAsBytesSync(), sourceBytes);

    final tags = reader.read(destination);
    expect(tags.title, 'New Title');
    expect(tags.artist, 'New Artist');
    expect(tags.album, 'New Album');
    expect(tags.albumArtist, 'New Album Artist');
    expect(tags.trackNumber, 3);
    expect(tags.discNumber, 1);
    expect(tags.year, 2024);
    expect(tags.genre, 'New Genre');
  });

  test('writes flac tags without touching the source', () {
    final source = copyFixture(gammaName);
    final sourceBytes = source.readAsBytesSync();
    final destination = File(p.join(temp.path, 'out.flac'));

    writeTagged(
      source,
      destination,
      makeSong(
        suffix: 'flac',
        releaseDate: Date(year: 2022),
        trackNr: 4,
        discNr: 1,
      ),
    );

    expect(destination.existsSync(), isTrue);
    expect(source.readAsBytesSync(), sourceBytes);

    final tags = reader.read(destination);
    expect(tags.title, 'New Title');
    expect(tags.artist, 'New Artist');
    expect(tags.album, 'New Album');
    expect(tags.albumArtist, 'New Album Artist');
    expect(tags.trackNumber, 4);
    expect(tags.discNumber, 1);
    expect(tags.year, 2022);
    expect(tags.genre, 'New Genre');
  });

  test('writes m4a tags without touching the source', () {
    final source = copyFixture(epsilonName);
    final sourceBytes = source.readAsBytesSync();
    final destination = File(p.join(temp.path, 'out.m4a'));

    writeTagged(
      source,
      destination,
      makeSong(
        suffix: 'm4a',
        releaseDate: Date(year: 2020),
        trackNr: 6,
        discNr: 1,
      ),
    );

    expect(destination.existsSync(), isTrue);
    expect(source.readAsBytesSync(), sourceBytes);

    // MP4 has no readable album artist atom; only these fields are asserted.
    final tags = reader.read(destination);
    expect(tags.title, 'New Title');
    expect(tags.artist, 'New Artist');
    expect(tags.album, 'New Album');
    expect(tags.trackNumber, 6);
    expect(tags.year, 2020);
    expect(tags.genre, 'New Genre');
  });

  for (final (name, outName, suffix) in [
    (betaName, 'out.ogg', 'ogg'),
    (deltaName, 'out.opus', 'opus'),
  ]) {
    test('rewrites $outName tags and keeps the audio payload', () {
      final source = copyFixture(name);
      final sourceBytes = source.readAsBytesSync();
      final sourceTags = reader.read(source);
      final destination = File(p.join(temp.path, outName));

      writeTagged(
        source,
        destination,
        makeSong(
          suffix: suffix,
          releaseDate: Date(year: 2018),
          trackNr: 2,
          discNr: 1,
        ),
      );

      expect(destination.existsSync(), isTrue);
      expect(source.readAsBytesSync(), sourceBytes);

      final tags = reader.read(destination);
      expect(tags.title, 'New Title');
      expect(tags.artist, 'New Artist');
      expect(tags.album, 'New Album');
      expect(tags.albumArtist, 'New Album Artist');
      expect(tags.trackNumber, 2);
      expect(tags.year, 2018);

      expect(tags.durationMs, isNotNull);
      expect(sourceTags.durationMs, isNotNull);
      expect(
        (tags.durationMs! - sourceTags.durationMs!).abs(),
        lessThanOrEqualTo(50),
      );
    });
  }

  test('picks the format from the extension over the song fields', () {
    final source = copyFixture(alphaName);
    final destination = File(p.join(temp.path, 'out.mp3'));

    // The song claims flac, but the authoritative extension is mp3, so the
    // mp3 writer must run and the destination stays readable as an mp3.
    writeTagged(
      source,
      destination,
      makeSong(suffix: 'flac', contentType: 'audio/flac'),
      extension: '.mp3',
    );

    expect(reader.read(destination).title, 'New Title');
  });

  test('copies unknown formats unchanged', () {
    final source = copyFixture(betaName);
    final sourceBytes = source.readAsBytesSync();
    final destination = File(p.join(temp.path, 'renamed.bin'));

    writeTagged(
      source,
      destination,
      makeSong(suffix: 'bin'),
    );

    expect(destination.readAsBytesSync(), sourceBytes);
  });

  test('Ogg CRC matches every page of the fixture', () {
    final bytes = File(fixturePath(betaName)).readAsBytesSync();
    var offset = 0;
    var pages = 0;
    while (offset + 27 <= bytes.length) {
      final segmentCount = bytes[offset + 26];
      var payloadLength = 0;
      for (var i = 0; i < segmentCount; i++) {
        payloadLength += bytes[offset + 27 + i];
      }
      final pageLength = 27 + segmentCount + payloadLength;
      final page = List<int>.from(bytes.sublist(offset, offset + pageLength));
      final stored =
          page[22] | (page[23] << 8) | (page[24] << 16) | (page[25] << 24);
      page[22] = page[23] = page[24] = page[25] = 0;
      expect(oggCrc32(page), stored, reason: 'page $pages');
      offset += pageLength;
      pages++;
    }
    expect(pages, greaterThan(1));
  });

  group('embedded cover art', () {
    late Uint8List sampleJpeg;
    late Uint8List samplePng;

    void writeTagged(
    File source,
    File destination,
    Song song, {
    String? extension,
    Uint8List? coverBytes,
  }) {
    final tagged = embedSongTagsBytes(
      source.readAsBytesSync(),
      song,
      extension: extension,
      coverBytes: coverBytes,
    );
    destination.writeAsBytesSync(tagged);
  }

  setUp(() {
      final image = img.Image(width: 4, height: 4);
      img.fill(image, color: img.ColorRgb8(0x33, 0x66, 0x99));
      sampleJpeg = Uint8List.fromList(img.encodeJpg(image, quality: 90));
      samplePng = Uint8List.fromList(img.encodePng(image));
    });

    for (final (fixture, outName, suffix) in [
      (alphaName, 'cover.mp3', 'mp3'),
      (gammaName, 'cover.flac', 'flac'),
      (epsilonName, 'cover.m4a', 'm4a'),
      (betaName, 'cover.ogg', 'ogg'),
      (deltaName, 'cover.opus', 'opus'),
    ]) {
      test('embeds JPEG cover art into $suffix and reads it back', () {
        final source = copyFixture(fixture);
        final destination = File(p.join(temp.path, outName));

        writeTagged(
          source,
          destination,
          makeSong(suffix: suffix, releaseDate: Date(year: 2024)),
          coverBytes: sampleJpeg,
        );

        final tags = reader.read(destination);
        expect(tags.title, 'New Title');
        expect(tags.cover, isNotNull);
        expect(tags.cover, sampleJpeg);
      });
    }

    test('normalizes PNG cover art to JPEG in embedSongTagsBytes', () {
      final sourceBytes = File(fixturePath(alphaName)).readAsBytesSync();
      final tagged = embedSongTagsBytes(
        Uint8List.fromList(sourceBytes),
        makeSong(suffix: 'mp3'),
        coverBytes: samplePng,
      );
      final out = File(p.join(temp.path, 'png_to_jpg.mp3'))
        ..writeAsBytesSync(tagged);

      final tags = reader.read(out);
      expect(tags.cover, isNotNull);
      expect(tags.cover!.length, greaterThan(2));
      expect(tags.cover![0], 0xFF);
      expect(tags.cover![1], 0xD8);
    });
  });
}
