/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crossonic/data/repositories/local_library/tag_bytes_writer.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

const _fixtureRoot = 'test/fixtures/local_library';
const _alphaMp3 = 'Test Artist/Second Album (2021)/01 - Alpha.mp3';
const _betaOgg = 'Test Artist/Second Album (2021)/02 - Beta.ogg';
const _gammaFlac = 'Test Artist/Second Album (2021)/03 - Gamma.flac';
const _deltaOpus = 'Test Artist/Second Album (2021)/04 - Delta.opus';
const _epsilonM4a = 'Test Artist/Second Album (2021)/05 - Epsilon.m4a';
const _oneFlac = 'Other Artist/Split Album (2020)/01 - One.flac';

const _fixtureFormats = [
  (format: 'mp3', file: _alphaMp3),
  (format: 'flac', file: _gammaFlac),
  (format: 'm4a', file: _epsilonM4a),
  (format: 'ogg', file: _betaOgg),
  (format: 'opus', file: _deltaOpus),
];

/// Builds the [Song] the writers should embed.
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

Uint8List _embed(
  Uint8List source,
  String format,
  Song song, {
  List<int>? coverBytes,
}) => embedSongTagsBytes(
  source,
  song,
  extension: '.$format',
  coverBytes: coverBytes,
);

void main() {
  late Directory temp;
  late AudioMetadataTagReader reader;
  late Uint8List sampleJpeg;
  late Uint8List sampleJpeg2;
  late Uint8List samplePng;

  String fixturePath(String relative) => p.join(_fixtureRoot, relative);

  Uint8List fixtureBytes(String relative) =>
      File(fixturePath(relative)).readAsBytesSync();

  LocalTags readBytes(Uint8List bytes, String name) {
    final file = File(p.join(temp.path, name))..writeAsBytesSync(bytes);
    return reader.read(file);
  }

  img.Image solidImage(int r, int g, int b) {
    final image = img.Image(width: 4, height: 4);
    img.fill(image, color: img.ColorRgb8(r, g, b));
    return image;
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tag_bytes_edge_test');
    reader = const AudioMetadataTagReader();
    sampleJpeg = Uint8List.fromList(
      img.encodeJpg(solidImage(0x33, 0x66, 0x99), quality: 90),
    );
    sampleJpeg2 = Uint8List.fromList(
      img.encodeJpg(solidImage(0xAA, 0x22, 0x11), quality: 90),
    );
    samplePng = Uint8List.fromList(img.encodePng(solidImage(0x33, 0x99, 0x33)));
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('detectAudioExtensionFromBytes', () {
    test('detects each fixture format from its leading bytes', () {
      expect(detectAudioExtensionFromBytes(fixtureBytes(_alphaMp3)), '.mp3');
      expect(detectAudioExtensionFromBytes(fixtureBytes(_betaOgg)), '.ogg');
      expect(detectAudioExtensionFromBytes(fixtureBytes(_gammaFlac)), '.flac');
      expect(detectAudioExtensionFromBytes(fixtureBytes(_deltaOpus)), '.opus');
      expect(detectAudioExtensionFromBytes(fixtureBytes(_epsilonM4a)), '.m4a');
    });

    test('falls back to mp3 for empty and garbage input', () {
      expect(detectAudioExtensionFromBytes(Uint8List(0)), '.mp3');
      final garbage = Uint8List.fromList([
        0xDE,
        0xAD,
        0xBE,
        0xEF,
        0x00,
        0x01,
        0x02,
        0x03,
        ...List.generate(64, (i) => (i * 37) & 0xFF),
      ]);
      expect(detectAudioExtensionFromBytes(garbage), '.mp3');
    });
  });

  test('unknown format returns the source bytes unchanged', () {
    final source = Uint8List.fromList(
      List.generate(64, (i) => (i * 7 + 5) & 0xFF),
    );
    final out = _embed(source, 'wav', makeSong(), coverBytes: sampleJpeg);
    expect(out, equals(source));

    final bySuffix = embedSongTagsBytes(
      source,
      makeSong(suffix: 'aiff'),
      coverBytes: sampleJpeg,
    );
    expect(bySuffix, equals(source));
  });

  group('corrupt and truncated input', () {
    test('mp3 returns tagged bytes without throwing', () {
      final alpha = fixtureBytes(_alphaMp3);
      final inputs = <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(utf8.encode('not mp3 data at all')),
        Uint8List.fromList(alpha.sublist(0, 120)),
      ];
      final song = makeSong();
      for (var i = 0; i < inputs.length; i++) {
        final out = _embed(inputs[i], 'mp3', song);
        expect(out.length, greaterThanOrEqualTo(10), reason: 'case $i');
        expect(latin1.decode(out.sublist(0, 3)), 'ID3', reason: 'case $i');
      }
    });

    test('flac throws a clear FormatException', () {
      final gamma = fixtureBytes(_gammaFlac);
      final inputs = <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(utf8.encode('fLaC')),
        Uint8List.fromList(utf8.encode('fLaC but no metadata')),
        Uint8List.fromList(gamma.sublist(0, 8)),
        Uint8List.fromList(gamma.sublist(0, 42)),
        Uint8List.fromList(gamma.sublist(0, 100)),
      ];
      final song = makeSong();
      for (var i = 0; i < inputs.length; i++) {
        expect(
          () => _embed(inputs[i], 'flac', song),
          throwsA(_formatException()),
          reason: 'case $i',
        );
      }
    });

    test('ogg throws a clear FormatException', () {
      final beta = fixtureBytes(_betaOgg);
      final badCodec = Uint8List.fromList([
        0x4F,
        0x67,
        0x67,
        0x53,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        1,
        7,
        ...ascii.encode('NotVorb'),
      ]);
      final corruptCapture = Uint8List.fromList(beta)..[0] = 0x58;
      final inputs = <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(utf8.encode('OggS garbage')),
        badCodec,
        corruptCapture,
        Uint8List.fromList(beta.sublist(0, 20)),
        Uint8List.fromList(beta.sublist(0, 70)),
        Uint8List.fromList(beta.sublist(0, 90)),
        Uint8List.fromList(beta.sublist(0, 100)),
      ];
      final song = makeSong();
      for (var i = 0; i < inputs.length; i++) {
        expect(
          () => _embed(inputs[i], 'ogg', song),
          throwsA(_formatException()),
          reason: 'case $i',
        );
      }
    });

    test('opus throws a clear FormatException', () {
      final delta = fixtureBytes(_deltaOpus);
      final corruptCapture = Uint8List.fromList(delta)..[0] = 0x58;
      final inputs = <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(utf8.encode('OggS garbage')),
        corruptCapture,
        Uint8List.fromList(delta.sublist(0, 20)),
        Uint8List.fromList(delta.sublist(0, 60)),
        Uint8List.fromList(delta.sublist(0, 100)),
        Uint8List.fromList(delta.sublist(0, 200)),
      ];
      final song = makeSong();
      for (var i = 0; i < inputs.length; i++) {
        expect(
          () => _embed(inputs[i], 'opus', song),
          throwsA(_formatException()),
          reason: 'case $i',
        );
      }
    });

    test('m4a throws a clear FormatException', () {
      final epsilon = fixtureBytes(_epsilonM4a);
      final inputs = <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(utf8.encode('not an mp4 stream')),
        Uint8List.fromList(utf8.encode('garbage!')),
        Uint8List.fromList([0, 0, 0, 20, ...ascii.encode('ftyp')]),
        Uint8List.fromList([0, 0, 0, 1, ...ascii.encode('ftyp')]),
        Uint8List.fromList(epsilon.sublist(0, 100)),
      ];
      final song = makeSong();
      for (var i = 0; i < inputs.length; i++) {
        expect(
          () => _embed(inputs[i], 'm4a', song),
          throwsA(_formatException()),
          reason: 'case $i',
        );
      }
    });
  });

  test('multi-disc track and disc numbers round-trip', () {
    final song = makeSong(
      title: 'Disc Two Track',
      trackNr: 12,
      discNr: 2,
      releaseDate: Date(year: 2023),
    );
    for (final fixture in _fixtureFormats) {
      final tagged = _embed(fixtureBytes(fixture.file), fixture.format, song);
      final tags = readBytes(tagged, 'disc.${fixture.format}');
      final reason = fixture.format;
      expect(tags.title, 'Disc Two Track', reason: reason);
      expect(tags.artist, 'New Artist', reason: reason);
      expect(tags.album, 'New Album', reason: reason);
      expect(tags.trackNumber, 12, reason: reason);
      expect(tags.discNumber, 2, reason: reason);
      expect(tags.year, 2023, reason: reason);
      expect(tags.genre, 'New Genre', reason: reason);
    }
  });

  test('unicode titles round-trip in every format', () {
    const title = 'Ünïcödé 日本語 🎵 – Ω';
    final song = makeSong(title: title);
    for (final fixture in _fixtureFormats) {
      final tagged = _embed(fixtureBytes(fixture.file), fixture.format, song);
      final tags = readBytes(tagged, 'unicode.${fixture.format}');
      expect(tags.title, title, reason: fixture.format);
    }
  });

  test('replaces existing covers in mp3, flac and m4a fixtures', () {
    const cases = [
      (format: 'mp3', file: _alphaMp3, name: 'replace.mp3'),
      (format: 'flac', file: _oneFlac, name: 'replace.flac'),
      (format: 'm4a', file: _epsilonM4a, name: 'replace.m4a'),
    ];
    final song = makeSong();
    for (final entry in cases) {
      final source = fixtureBytes(entry.file);
      expect(
        readBytes(source, 'before_${entry.name}').cover,
        isNotNull,
        reason: '${entry.format} fixture should have a cover',
      );
      final tagged = _embed(
        source,
        entry.format,
        song,
        coverBytes: sampleJpeg2,
      );
      final tags = readBytes(tagged, entry.name);
      expect(tags.title, 'New Title', reason: entry.format);
      expect(tags.cover, equals(sampleJpeg2), reason: entry.format);
      expect(_coverEntryCount(entry.format, tagged), 1, reason: entry.format);
    }
  });

  test('replaces a previously embedded cover in ogg and opus', () {
    final song = makeSong();
    for (final fixture in _fixtureFormats.where(
      (f) => f.format == 'ogg' || f.format == 'opus',
    )) {
      final source = fixtureBytes(fixture.file);
      final first = _embed(
        source,
        fixture.format,
        song,
        coverBytes: sampleJpeg,
      );
      expect(
        readBytes(first, 'first_${fixture.format}').cover,
        equals(sampleJpeg),
        reason: fixture.format,
      );
      final second = _embed(
        first,
        fixture.format,
        song,
        coverBytes: sampleJpeg2,
      );
      final tags = readBytes(second, 'second_${fixture.format}');
      expect(tags.cover, equals(sampleJpeg2), reason: fixture.format);
      expect(
        _coverEntryCount(fixture.format, second),
        1,
        reason: fixture.format,
      );
    }
  });

  test('tagging twice keeps tags readable without duplicate covers', () {
    final song = makeSong(
      title: 'Twice Tagged',
      trackNr: 5,
      discNr: 2,
      releaseDate: Date(year: 2025),
    );
    final normalizedPng = normalizeCoverJpeg(samplePng);
    for (final fixture in _fixtureFormats) {
      final once = _embed(
        fixtureBytes(fixture.file),
        fixture.format,
        song,
        coverBytes: samplePng,
      );
      final twice = _embed(once, fixture.format, song, coverBytes: samplePng);
      final tags = readBytes(twice, 'twice.${fixture.format}');
      final reason = fixture.format;
      expect(tags.title, 'Twice Tagged', reason: reason);
      expect(tags.trackNumber, 5, reason: reason);
      expect(tags.discNumber, 2, reason: reason);
      expect(tags.cover, equals(normalizedPng), reason: reason);
      expect(
        _coverEntryCount(fixture.format, twice),
        1,
        reason: '$reason duplicated cover entry',
      );
      if (fixture.format == 'flac') {
        expect(_countFlacBlocks(twice, 4), 1, reason: reason);
      }
      if (fixture.format == 'm4a') {
        expect(_countMp4Boxes(twice, 'ilst'), 1, reason: reason);
      }
      expect(twice.length, once.length, reason: '$reason size stable');
      expect(twice, equals(once), reason: '$reason bytes idempotent');
    }
  });

  test('normalizes PNG cover art to JPEG in every format', () {
    final expected = normalizeCoverJpeg(samplePng);
    expect(expected.sublist(0, 2), equals([0xFF, 0xD8]));
    final song = makeSong();
    for (final fixture in _fixtureFormats) {
      final tagged = _embed(
        fixtureBytes(fixture.file),
        fixture.format,
        song,
        coverBytes: samplePng,
      );
      final tags = readBytes(tagged, 'png.${fixture.format}');
      final reason = fixture.format;
      expect(tags.cover, isNotNull, reason: reason);
      expect(tags.cover, equals(expected), reason: reason);
      expect(tags.cover!.sublist(0, 2), equals([0xFF, 0xD8]), reason: reason);
      expect(img.decodeJpg(tags.cover!), isNotNull, reason: reason);
    }
  });

  for (final (format, file) in const [
    ('ogg', _betaOgg),
    ('opus', _deltaOpus),
  ]) {
    test('$format pages keep valid CRCs and unchanged audio pages', () {
      final source = fixtureBytes(file);
      final sourcePages = _parseOggPages(source);
      expect(sourcePages.length, greaterThan(2));
      final song = makeSong(
        title: 'CRC Page Check',
        releaseDate: Date(year: 2024),
      );
      final tagged = _embed(source, format, song, coverBytes: sampleJpeg);
      final pages = _parseOggPages(tagged);
      for (var i = 0; i < pages.length; i++) {
        expect(
          _oggPageCrcValid(pages[i]),
          isTrue,
          reason: '$format page $i has invalid CRC',
        );
      }
      final beforeAudio = sourcePages
          .where((page) => page.hasNonZeroGranule)
          .toList();
      final afterAudio = pages.where((page) => page.hasNonZeroGranule).toList();
      expect(beforeAudio.length, greaterThan(1), reason: format);
      expect(
        afterAudio.length,
        beforeAudio.length,
        reason: '$format audio page count changed',
      );
      for (var i = 0; i < beforeAudio.length; i++) {
        _expectSameAudioPage(beforeAudio[i], afterAudio[i]);
      }
      final tags = readBytes(tagged, 'crc_$format');
      expect(tags.title, 'CRC Page Check');
      expect(tags.cover, equals(sampleJpeg));
    });
  }

  for (final is64 in const [false, true]) {
    final tableName = is64 ? 'co64' : 'stco';
    test('m4a keeps mdat and $tableName offsets aligned when moov grows', () {
      final sample = Uint8List.fromList(
        List.generate(64, (i) => (i * 7 + 3) & 0xFF),
      );
      final source = _buildSyntheticM4a(sample, co64: is64);
      final oldBoxes = _parseMp4Boxes(source);
      final oldMoov = oldBoxes.firstWhere((box) => box.type == 'moov');
      final oldMdat = oldBoxes.firstWhere((box) => box.type == 'mdat');
      expect(oldMdat.payload, equals(sample));
      final oldTable = _findMp4Box(oldMoov.payload, [
        'trak',
        'mdia',
        'minf',
        'stbl',
        tableName,
      ]);
      expect(oldTable, isNotNull);
      final oldOffset = is64
          ? _readU64BE(oldTable!.payload, 8)
          : _readU32BE(oldTable!.payload, 8);
      expect(oldOffset, oldMdat.start + 8);

      final song = makeSong(title: 'Moov First', releaseDate: Date(year: 2024));
      final tagged = _embed(source, 'm4a', song, coverBytes: sampleJpeg);
      final newBoxes = _parseMp4Boxes(tagged);
      final newMoov = newBoxes.firstWhere((box) => box.type == 'moov');
      final newMdat = newBoxes.firstWhere((box) => box.type == 'mdat');
      expect(newMdat.payload, equals(sample));
      expect(newMoov.totalSize, greaterThan(oldMoov.totalSize));
      final delta = newMoov.totalSize - oldMoov.totalSize;
      final newTable = _findMp4Box(newMoov.payload, [
        'trak',
        'mdia',
        'minf',
        'stbl',
        tableName,
      ]);
      expect(newTable, isNotNull);
      final newOffset = is64
          ? _readU64BE(newTable!.payload, 8)
          : _readU32BE(newTable!.payload, 8);
      expect(newOffset, oldOffset + delta);
      expect(
        Uint8List.sublistView(tagged, newOffset, newOffset + sample.length),
        equals(sample),
      );
    });
  }

  test('M4A preserves 64-bit largesize mdat header verbatim', () {
    final ftyp = _makeMp4Box('ftyp', Uint8List.fromList(latin1.encode('M4A ')));
    final moov = _makeMp4Box('moov', Uint8List(0));
    final sample = Uint8List.fromList([0xAA, 0xBB, 0xCC, 0xDD]);
    final mdatTotal = 16 + sample.length;
    final mdat = BytesBuilder(copy: false)
      ..add([0, 0, 0, 1])
      ..add(latin1.encode('mdat'))
      ..add([0, 0, 0, 0, 0, 0, 0, mdatTotal])
      ..add(sample);
    final input = Uint8List.fromList([...ftyp, ...moov, ...mdat.takeBytes()]);

    final tagged = embedSongTagsBytes(
      input,
      makeSong(suffix: 'm4a', title: 'Large Box'),
      extension: '.m4a',
    );
    final outBoxes = _parseMp4Boxes(tagged);
    final outMdat = outBoxes.firstWhere((b) => b.type == 'mdat');
    expect(_readU32BE(tagged, outMdat.start), 1);
    expect(_readU64BE(tagged, outMdat.start + 8), mdatTotal);
    expect(outMdat.payload, equals(sample));
  });

  test('M4A without a moov box throws FormatException', () {
    final ftyp = _makeMp4Box('ftyp', Uint8List.fromList(latin1.encode('M4A ')));
    final mdat = _makeMp4Box('mdat', Uint8List.fromList([1, 2, 3, 4]));
    final input = Uint8List.fromList([...ftyp, ...mdat]);

    expect(
      () => embedSongTagsBytes(input, makeSong(suffix: 'm4a'), extension: '.m4a'),
      throwsA(_formatException()),
    );
  });
}

Matcher _formatException() =>
    isA<FormatException>().having((e) => e.message, 'message', isNotEmpty);

int _coverEntryCount(String format, Uint8List bytes) => switch (format) {
  'mp3' => _countMp3Frames(bytes, 'APIC'),
  'flac' => _countFlacBlocks(bytes, 6),
  'm4a' => _countMp4Boxes(bytes, 'covr'),
  'ogg' || 'opus' => _countAsciiSequence(bytes, 'METADATA_BLOCK_PICTURE='),
  _ => 0,
};

bool _asciiAt(List<int> data, int offset, String value) {
  if (data.length < offset + value.length) return false;
  for (var i = 0; i < value.length; i++) {
    if (data[offset + i] != value.codeUnitAt(i)) return false;
  }
  return true;
}

int _countAsciiSequence(List<int> data, String value) {
  final needle = utf8.encode(value);
  var count = 0;
  for (var i = 0; i + needle.length <= data.length; i++) {
    var matches = true;
    for (var j = 0; j < needle.length; j++) {
      if (data[i + j] != needle[j]) {
        matches = false;
        break;
      }
    }
    if (matches) count++;
  }
  return count;
}

int _syncSafe32(List<int> data, int offset) =>
    ((data[offset] & 0x7F) << 21) |
    ((data[offset + 1] & 0x7F) << 14) |
    ((data[offset + 2] & 0x7F) << 7) |
    (data[offset + 3] & 0x7F);

int _countMp3Frames(Uint8List data, String frameId) {
  if (data.length < 10 || !_asciiAt(data, 0, 'ID3')) return 0;
  final size = _syncSafe32(data, 6);
  final footer = (data[5] & 0x10) != 0 ? 10 : 0;
  final end = 10 + size + footer;
  var offset = 10;
  var count = 0;
  while (offset + 10 <= end && offset + 10 <= data.length) {
    final id = latin1.decode(data.sublist(offset, offset + 4));
    if (id.codeUnitAt(0) == 0) break;
    final length = _syncSafe32(data, offset + 4);
    if (length <= 0 || offset + 10 + length > end) break;
    if (id == frameId) count++;
    offset += 10 + length;
  }
  return count;
}

int _countFlacBlocks(Uint8List data, int type) {
  if (data.length < 4 || !_asciiAt(data, 0, 'fLaC')) return 0;
  var offset = 4;
  var count = 0;
  while (offset + 4 <= data.length) {
    final header = data[offset];
    final last = (header & 0x80) != 0;
    final blockType = header & 0x7F;
    final length =
        (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];
    if (blockType == type) count++;
    offset += 4 + length;
    if (last) break;
  }
  return count;
}

int _readU32LE(List<int> data, int offset) =>
    data[offset] |
    (data[offset + 1] << 8) |
    (data[offset + 2] << 16) |
    (data[offset + 3] << 24);

int _readU32BE(List<int> data, int offset) =>
    ((data[offset] & 0xFF) << 24) |
    ((data[offset + 1] & 0xFF) << 16) |
    ((data[offset + 2] & 0xFF) << 8) |
    (data[offset + 3] & 0xFF);

int _readU64BE(List<int> data, int offset) {
  final hi = _readU32BE(data, offset);
  final lo = _readU32BE(data, offset + 4);
  return hi * 0x100000000 + lo;
}

List<int> _u32be(int value) => [
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

List<int> _u64be(int value) {
  final hi = value ~/ 0x100000000;
  final lo = value - hi * 0x100000000;
  return [..._u32be(hi), ..._u32be(lo)];
}

Uint8List _makeMp4Box(String type, List<int> payload) {
  final builder = BytesBuilder(copy: false);
  builder.add(_u32be(payload.length + 8));
  builder.add(latin1.encode(type));
  builder.add(payload);
  return builder.takeBytes();
}

Uint8List _buildSyntheticM4a(Uint8List sample, {required bool co64}) {
  Uint8List buildMoov(int mdatDataOffset) {
    final entry = co64 ? _u64be(mdatDataOffset) : _u32be(mdatDataOffset);
    final offsetTable = _makeMp4Box(co64 ? 'co64' : 'stco', [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      1,
      ...entry,
    ]);
    final stbl = _makeMp4Box('stbl', offsetTable);
    return _makeMp4Box(
      'moov',
      _makeMp4Box('trak', _makeMp4Box('mdia', _makeMp4Box('minf', stbl))),
    );
  }

  final ftyp = _makeMp4Box('ftyp', [
    ...latin1.encode('M4A '),
    0,
    0,
    0,
    0,
    ...latin1.encode('isom'),
  ]);
  final placeholder = buildMoov(0);
  final mdatDataOffset = ftyp.length + placeholder.length + 8;
  final moov = buildMoov(mdatDataOffset);
  final mdat = _makeMp4Box('mdat', sample);
  return Uint8List.fromList([...ftyp, ...moov, ...mdat]);
}

class _TestMp4Box {
  const _TestMp4Box({
    required this.type,
    required this.start,
    required this.totalSize,
    required this.payload,
  });

  final String type;
  final int start;
  final int totalSize;
  final Uint8List payload;
}

List<_TestMp4Box> _parseMp4Boxes(Uint8List data) {
  final boxes = <_TestMp4Box>[];
  var offset = 0;
  while (offset + 8 <= data.length) {
    final rawSize = _readU32BE(data, offset);
    final type = latin1.decode(
      Uint8List.sublistView(data, offset + 4, offset + 8),
    );
    var headerSize = 8;
    var totalSize = rawSize;
    if (rawSize == 0) {
      totalSize = data.length - offset;
    } else if (rawSize == 1) {
      expect(
        offset + 16 <= data.length,
        isTrue,
        reason: 'truncated 64-bit MP4 box',
      );
      totalSize = _readU64BE(data, offset + 8);
      headerSize = 16;
    }
    expect(totalSize, greaterThanOrEqualTo(headerSize));
    expect(offset + totalSize, lessThanOrEqualTo(data.length));
    boxes.add(
      _TestMp4Box(
        type: type,
        start: offset,
        totalSize: totalSize,
        payload: Uint8List.sublistView(
          data,
          offset + headerSize,
          offset + totalSize,
        ),
      ),
    );
    offset += totalSize;
  }
  return boxes;
}

_TestMp4Box? _findMp4Box(Uint8List data, List<String> path) {
  var boxes = _parseMp4Boxes(data);
  _TestMp4Box? found;
  for (var i = 0; i < path.length; i++) {
    found = null;
    for (final box in boxes) {
      if (box.type == path[i]) {
        found = box;
        break;
      }
    }
    if (found == null) return null;
    if (i + 1 < path.length) boxes = _parseMp4Boxes(found.payload);
  }
  return found;
}

int _countMp4Boxes(Uint8List data, String target) {
  var count = 0;
  void visit(List<_TestMp4Box> boxes) {
    for (final box in boxes) {
      if (box.type == target) count++;
      if (const {
        'moov',
        'trak',
        'mdia',
        'minf',
        'stbl',
        'udta',
        'ilst',
      }.contains(box.type)) {
        visit(_parseMp4Boxes(box.payload));
      } else if (box.type == 'meta' && box.payload.length >= 4) {
        visit(_parseMp4Boxes(Uint8List.sublistView(box.payload, 4)));
      }
    }
  }

  visit(_parseMp4Boxes(data));
  return count;
}

class _OggPageView {
  const _OggPageView({
    required this.raw,
    required this.headerType,
    required this.granuleBytes,
    required this.serial,
    required this.sequence,
    required this.lacing,
    required this.payload,
  });

  final Uint8List raw;
  final int headerType;
  final Uint8List granuleBytes;
  final int serial;
  final int sequence;
  final Uint8List lacing;
  final Uint8List payload;

  bool get hasNonZeroGranule => granuleBytes.any((b) => b != 0);
}

List<_OggPageView> _parseOggPages(Uint8List data) {
  final pages = <_OggPageView>[];
  var offset = 0;
  while (offset < data.length) {
    expect(offset + 27 <= data.length, isTrue, reason: 'Ogg page header');
    expect(_asciiAt(data, offset, 'OggS'), isTrue, reason: 'Ogg capture');
    final segmentCount = data[offset + 26];
    final lacingStart = offset + 27;
    expect(
      lacingStart + segmentCount <= data.length,
      isTrue,
      reason: 'Ogg lacing table',
    );
    final lacing = Uint8List.sublistView(
      data,
      lacingStart,
      lacingStart + segmentCount,
    );
    var payloadLength = 0;
    for (final value in lacing) {
      payloadLength += value;
    }
    final payloadStart = lacingStart + segmentCount;
    final end = payloadStart + payloadLength;
    expect(end <= data.length, isTrue, reason: 'Ogg page payload');
    pages.add(
      _OggPageView(
        raw: Uint8List.sublistView(data, offset, end),
        headerType: data[offset + 5],
        granuleBytes: Uint8List.sublistView(data, offset + 6, offset + 14),
        serial: _readU32LE(data, offset + 14),
        sequence: _readU32LE(data, offset + 18),
        lacing: lacing,
        payload: Uint8List.sublistView(data, payloadStart, end),
      ),
    );
    offset = end;
  }
  return pages;
}

bool _oggPageCrcValid(_OggPageView page) {
  final raw = page.raw;
  final stored = raw[22] | (raw[23] << 8) | (raw[24] << 16) | (raw[25] << 24);
  final copy = Uint8List.fromList(raw);
  for (var i = 22; i < 26; i++) {
    copy[i] = 0;
  }
  return oggCrc32(copy) == stored;
}

void _expectSameAudioPage(_OggPageView before, _OggPageView after) {
  expect(after.headerType, before.headerType);
  expect(after.granuleBytes, equals(before.granuleBytes));
  expect(after.serial, before.serial);
  expect(after.lacing, equals(before.lacing));
  expect(after.payload, equals(before.payload));
  final beforeRaw = Uint8List.fromList(before.raw);
  final afterRaw = Uint8List.fromList(after.raw);
  for (var i = 18; i < 26; i++) {
    beforeRaw[i] = 0;
    afterRaw[i] = 0;
  }
  expect(afterRaw, equals(beforeRaw));
}
