/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:typed_data';

import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:image/image.dart' as img;

/// Known audio container extensions handled by the tagger and sync store.
const taggedAudioExtensions = <String>{'.mp3', '.flac', '.ogg', '.opus', '.m4a'};

/// Normalizes [bytes] to JPEG when possible: a JPEG source is kept verbatim,
/// anything else is decoded and re-encoded as JPEG (an undecodable payload is
/// returned unchanged so cover art is never lost).
Uint8List normalizeCoverJpeg(List<int> bytes) {
  final raw = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  if (raw.length >= 2 && raw[0] == 0xFF && raw[1] == 0xD8) return raw;
  final decoded = img.decodeImage(raw);
  if (decoded == null) return raw;
  return Uint8List.fromList(img.encodeJpg(decoded, quality: 90));
}

bool _isPng(List<int> bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x89 &&
    bytes[1] == 0x50 &&
    bytes[2] == 0x4E &&
    bytes[3] == 0x47;

String _coverMime(List<int> bytes) =>
    _isPng(bytes) ? 'image/png' : 'image/jpeg';

/// Detects the audio container extension from the leading bytes of [data].
String detectAudioExtensionFromBytes(Uint8List data) {
  if (_asciiEquals(data, 0, 'fLaC')) return '.flac';
  if (_asciiEquals(data, 0, 'OggS')) {
    final limit = data.length < 256 ? data.length : 256;
    for (var i = 0; i <= limit - 8; i++) {
      if (_asciiEquals(data, i, 'OpusHead')) return '.opus';
    }
    return '.ogg';
  }
  if (_asciiEquals(data, 4, 'ftyp')) return '.m4a';
  return '.mp3';
}

/// Builds a standard FLAC METADATA_BLOCK_PICTURE payload (block type 6),
/// shared by FLAC picture blocks and Ogg/Opus `METADATA_BLOCK_PICTURE` tags.
Uint8List buildFlacPictureBlock(List<int> coverBytes) {
  final normalized = normalizeCoverJpeg(coverBytes);
  final mime = utf8.encode(_coverMime(normalized));
  final builder = BytesBuilder(copy: false);
  _writeUint32BE(builder, 3); // Cover (front)
  _writeUint32BE(builder, mime.length);
  builder.add(mime);
  _writeUint32BE(builder, 0); // description length
  _writeUint32BE(builder, 0); // width
  _writeUint32BE(builder, 0); // height
  _writeUint32BE(builder, 0); // color depth
  _writeUint32BE(builder, 0); // indexed color count
  _writeUint32BE(builder, normalized.length);
  builder.add(normalized);
  return builder.takeBytes();
}

/// Pure-Dart byte-level tag and cover embedder, usable on both native and web.
///
/// Embeds [song]'s tags and optional [coverBytes] into [sourceBytes] for MP3,
/// FLAC, M4A/MP4, OGG, and Opus. Unknown formats are returned unchanged.
Uint8List embedSongTagsBytes(
  Uint8List sourceBytes,
  Song song, {
  String? extension,
  List<int>? coverBytes,
}) {
  final format = _resolveFormat(extension, song);
  switch (format) {
    case 'mp3':
      return const Id3v24BytesWriter().writeBytes(
        sourceBytes,
        song,
        coverBytes: coverBytes,
      );
    case 'flac':
      return const FlacBytesWriter().writeBytes(
        sourceBytes,
        song,
        coverBytes: coverBytes,
      );
    case 'm4a' || 'mp4':
      return const Mp4BytesWriter().writeBytes(
        sourceBytes,
        song,
        coverBytes: coverBytes,
      );
    case 'ogg' || 'opus':
      return const OggBytesWriter().writeBytes(
        sourceBytes,
        song,
        coverBytes: coverBytes,
      );
    default:
      return sourceBytes;
  }
}

const _knownSuffixes = {'mp3', 'flac', 'ogg', 'opus', 'm4a', 'mp4'};

String _resolveFormat(String? extension, Song song) {
  if (extension != null && extension.isNotEmpty) {
    return _stripDot(extension);
  }
  final suffix = song.suffix?.trim().toLowerCase();
  if (suffix != null && _knownSuffixes.contains(suffix)) return suffix;
  return _fromContentType(song.contentType) ?? '';
}

String _stripDot(String value) => value.startsWith('.')
    ? value.substring(1).toLowerCase()
    : value.toLowerCase();

String? _fromContentType(String? contentType) {
  final normalized = contentType?.split(';').first.trim().toLowerCase();
  switch (normalized) {
    case 'audio/opus':
      return 'opus';
    case 'audio/ogg':
      return 'ogg';
    case 'audio/mp4' || 'audio/aac':
      return 'm4a';
    case 'audio/mpeg' || 'audio/mp3' || 'audio/x-mpeg' || 'audio/mpeg3':
      return 'mp3';
    case 'audio/flac' || 'audio/x-flac':
      return 'flac';
    default:
      return null;
  }
}

int? _yearOf(Song song) => song.releaseDate?.year ?? song.originalDate?.year;

String _albumArtistOf(Song song) =>
    song.artists.isEmpty ? song.displayArtist : song.artists.first.name;

/// The Vorbis-comment fields written for FLAC and Ogg/Opus.
List<String> vorbisTagComments(Song song, {List<int>? coverBytes}) {
  final year = _yearOf(song);
  final albumArtist = _albumArtistOf(song);
  final firstGenre = song.genres.isEmpty ? null : song.genres.first;
  return [
    'TITLE=${song.title}',
    'ARTIST=${song.displayArtist}',
    if (song.album != null) 'ALBUM=${song.album!.name}',
    'ALBUMARTIST=$albumArtist',
    if (song.trackNr != null) 'TRACKNUMBER=${song.trackNr}',
    if (song.discNr != null) 'DISCNUMBER=${song.discNr}',
    if (year != null) 'DATE=$year',
    if (firstGenre != null) 'GENRE=$firstGenre',
    if (coverBytes != null && coverBytes.isNotEmpty)
      'METADATA_BLOCK_PICTURE=${base64Encode(buildFlacPictureBlock(coverBytes))}',
  ];
}

void _writeVorbisCommentBody(
  BytesBuilder builder,
  String vendorString,
  List<String> comments,
) {
  final vendor = utf8.encode(vendorString);
  _writeUint32LE(builder, vendor.length);
  builder.add(vendor);
  _writeUint32LE(builder, comments.length);
  for (final comment in comments) {
    final encoded = utf8.encode(comment);
    _writeUint32LE(builder, encoded.length);
    builder.add(encoded);
  }
}

/// Pure-Dart ID3v2.4 tag writer for MP3 streams, including APIC cover art.
class Id3v24BytesWriter {
  const Id3v24BytesWriter();

  Uint8List writeBytes(Uint8List data, Song song, {List<int>? coverBytes}) {
    final audioStart = _skipExistingId3v2(data);
    final frames = BytesBuilder(copy: false);

    _addTextFrame(frames, 'TIT2', song.title);
    _addTextFrame(frames, 'TPE1', song.displayArtist);
    if (song.album != null) {
      _addTextFrame(frames, 'TALB', song.album!.name);
    }
    if (song.artists.isNotEmpty) {
      _addTextFrame(frames, 'TPE2', song.artists.first.name);
    }
    if (song.trackNr != null) {
      _addTextFrame(frames, 'TRCK', song.trackNr.toString());
    }
    if (song.discNr != null) {
      _addTextFrame(frames, 'TPOS', song.discNr.toString());
    }
    final year = _yearOf(song);
    if (year != null) {
      _addTextFrame(frames, 'TDRC', year.toString());
    }
    if (song.genres.isNotEmpty) {
      _addTextFrame(frames, 'TCON', song.genres.join('\x00'));
    }
    if (coverBytes != null && coverBytes.isNotEmpty) {
      _addApicFrame(frames, normalizeCoverJpeg(coverBytes));
    }

    final frameBytes = frames.takeBytes();
    final out = BytesBuilder(copy: false);
    out.add(const [0x49, 0x44, 0x33, 0x04, 0x00, 0x00]); // ID3v2.4.0, flags=0
    _writeSyncSafe32(out, frameBytes.length);
    out.add(frameBytes);
    out.add(audioStart == 0 ? data : Uint8List.sublistView(data, audioStart));
    return out.takeBytes();
  }

  static int _skipExistingId3v2(Uint8List data) {
    if (data.length < 10 || !_asciiEquals(data, 0, 'ID3')) {
      return 0;
    }
    final flags = data[5];
    final size =
        ((data[6] & 0x7F) << 21) |
        ((data[7] & 0x7F) << 14) |
        ((data[8] & 0x7F) << 7) |
        (data[9] & 0x7F);
    final footer = (flags & 0x10) != 0 ? 10 : 0;
    final end = 10 + size + footer;
    return end <= data.length ? end : 0;
  }

  static void _addTextFrame(BytesBuilder builder, String id, String value) {
    if (value.isEmpty) return;
    final encoded = utf8.encode(value);
    final payload = BytesBuilder(copy: false)
      ..addByte(0x03) // UTF-8
      ..add(encoded);
    _addFrame(builder, id, payload.takeBytes());
  }

  static void _addApicFrame(BytesBuilder builder, Uint8List imageBytes) {
    final mime = latin1.encode(_coverMime(imageBytes));
    final payload = BytesBuilder(copy: false)
      ..addByte(0x00) // ISO-8859-1
      ..add(mime)
      ..addByte(0x00) // mime terminator
      ..addByte(0x03) // front cover
      ..addByte(0x00) // empty description terminator
      ..add(imageBytes);
    _addFrame(builder, 'APIC', payload.takeBytes());
  }

  static void _addFrame(BytesBuilder builder, String id, Uint8List payload) {
    builder.add(latin1.encode(id));
    _writeSyncSafe32(builder, payload.length);
    builder.add(const [0x00, 0x00]); // frame flags
    builder.add(payload);
  }

  static void _writeSyncSafe32(BytesBuilder builder, int value) {
    builder.add([
      (value >> 21) & 0x7F,
      (value >> 14) & 0x7F,
      (value >> 7) & 0x7F,
      value & 0x7F,
    ]);
  }
}

/// Pure-Dart FLAC metadata block writer (Vorbis comment + PICTURE block).
class FlacBytesWriter {
  const FlacBytesWriter();

  static const _marker = [0x66, 0x4C, 0x61, 0x43]; // "fLaC"
  static const _streamInfo = 0;
  static const _vorbisComment = 4;
  static const _picture = 6;

  Uint8List writeBytes(Uint8List data, Song song, {List<int>? coverBytes}) {
    if (!_asciiEquals(data, 0, 'fLaC')) {
      throw const FormatException('Not a FLAC stream');
    }
    final blocks = <_FlacBlock>[];
    var offset = 4;
    var sawLast = false;
    while (offset + 4 <= data.length) {
      final header = data[offset];
      final last = (header & 0x80) != 0;
      final type = header & 0x7F;
      final length =
          (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];
      final start = offset + 4;
      final end = start + length;
      if (end > data.length) {
        throw const FormatException('Truncated FLAC metadata block');
      }
      blocks.add(_FlacBlock(type, Uint8List.sublistView(data, start, end)));
      offset = end;
      if (last) {
        sawLast = true;
        break;
      }
    }
    if (blocks.isEmpty || blocks.first.type != _streamInfo) {
      throw const FormatException('FLAC stream has no STREAMINFO block');
    }
    if (!sawLast) {
      throw const FormatException('FLAC stream has no last metadata block');
    }
    final audio = Uint8List.sublistView(data, offset);

    final commentBlock = _FlacBlock(_vorbisComment, _commentPayload(song));
    final pictureBlock = coverBytes != null && coverBytes.isNotEmpty
        ? _FlacBlock(_picture, buildFlacPictureBlock(coverBytes))
        : null;

    final output = <_FlacBlock>[];
    var insertedComment = false;
    var insertedPicture = false;
    for (final block in blocks) {
      if (block.type == _vorbisComment) {
        if (!insertedComment) {
          output.add(commentBlock);
          insertedComment = true;
        }
        continue;
      }
      if (pictureBlock != null && block.type == _picture) {
        if (!insertedPicture) {
          output.add(pictureBlock);
          insertedPicture = true;
        }
        continue;
      }
      output.add(block);
    }
    if (!insertedComment) output.add(commentBlock);
    if (pictureBlock != null && !insertedPicture) output.add(pictureBlock);

    final builder = BytesBuilder(copy: false);
    builder.add(_marker);
    for (var i = 0; i < output.length; i++) {
      final block = output[i];
      final isLast = i == output.length - 1;
      final length = block.data.length;
      if (length > 0xFFFFFF) {
        throw const FormatException('FLAC metadata block exceeds 24-bit limit');
      }
      builder.add([
        (isLast ? 0x80 : 0x00) | (block.type & 0x7F),
        (length >> 16) & 0xFF,
        (length >> 8) & 0xFF,
        length & 0xFF,
      ]);
      builder.add(block.data);
    }
    builder.add(audio);
    return builder.takeBytes();
  }

  static Uint8List _commentPayload(Song song) {
    final builder = BytesBuilder(copy: false);
    _writeVorbisCommentBody(builder, 'Crossonic', vorbisTagComments(song));
    return builder.takeBytes();
  }
}

class _FlacBlock {
  _FlacBlock(this.type, this.data);

  final int type;
  final Uint8List data;
}

/// The codec carried by an Ogg stream.
enum OggCodec { vorbis, opus }

/// Pure-Dart Ogg Vorbis / Opus comment writer with `METADATA_BLOCK_PICTURE`.
///
/// Granule positions stay as raw 8-byte arrays so 64-bit values (including `-1`
/// on continuation pages) never suffer 32-bit JS bitwise truncation on web.
class OggBytesWriter {
  const OggBytesWriter();

  static final Uint8List _granuleZero = Uint8List(8);
  static final Uint8List _granuleContinuation = Uint8List.fromList(
    const [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF],
  );

  Uint8List writeBytes(Uint8List data, Song song, {List<int>? coverBytes}) {
    final pages = _parsePages(data);
    if (pages.isEmpty) {
      throw const FormatException('Not an Ogg stream');
    }

    final codec = _detectCodec(pages.first.payload);
    if (codec == null) {
      throw const FormatException('Not a Vorbis or Opus stream');
    }

    final commentEnd = pages.indexWhere(
      (page) => page.packets.any((packet) => _isCommentPacket(codec, packet)),
    );
    if (commentEnd < 0) {
      throw const FormatException('Ogg stream has no comment packet');
    }
    var commentStart = commentEnd;
    while (commentStart > 0 &&
        ((pages[commentStart].headerType & 0x01) != 0 ||
            pages[commentStart - 1].startIndex ==
                pages[commentEnd].startIndex)) {
      commentStart--;
    }
    var headerEnd = commentEnd;
    if (codec == OggCodec.vorbis) {
      final setupEnd = pages.indexWhere(
        (page) => page.packets.any(_isVorbisSetupPacket),
        commentEnd,
      );
      if (setupEnd >= 0) {
        headerEnd = setupEnd;
      }
    }
    while (headerEnd + 1 < pages.length &&
        pages[headerEnd].lacing.isNotEmpty &&
        pages[headerEnd].lacing.last == 255) {
      headerEnd++;
    }

    final headerPackets = <Uint8List>[];
    for (var i = commentStart; i <= headerEnd; i++) {
      headerPackets.addAll(pages[i].packets);
    }
    final commentIndex = headerPackets.indexWhere(
      (packet) => _isCommentPacket(codec, packet),
    );
    if (commentIndex < 0) {
      throw const FormatException('Ogg stream has no comment packet');
    }
    final commentPage = pages[commentEnd];
    final vendor = _readVendor(codec, headerPackets[commentIndex]);
    headerPackets[commentIndex] = _buildCommentPacket(
      codec,
      song,
      vendor,
      coverBytes: coverBytes,
    );

    final preserveEos =
        headerEnd == pages.length - 1 &&
        (pages[headerEnd].headerType & 0x04) != 0;

    final builder = BytesBuilder(copy: false);
    var sequence = 0;
    for (var i = 0; i < commentStart; i++) {
      builder.add(_withSequenceAndCrc(pages[i], sequence));
      sequence++;
    }
    for (var i = 0; i < headerPackets.length; i++) {
      final isLastPacket = i == headerPackets.length - 1;
      for (final page in _commentPages(
        headerPackets[i],
        commentPage.serial,
        isEos: preserveEos && isLastPacket,
      )) {
        builder.add(_withSequenceAndCrc(page, sequence));
        sequence++;
      }
    }
    for (var i = headerEnd + 1; i < pages.length; i++) {
      builder.add(_withSequenceAndCrc(pages[i], sequence));
      sequence++;
    }

    return builder.takeBytes();
  }

  static OggCodec? _detectCodec(Uint8List packet0) {
    if (packet0.length >= 7 &&
        packet0[0] == 0x01 &&
        _asciiEquals(packet0, 1, 'vorbis')) {
      return OggCodec.vorbis;
    }
    if (_asciiEquals(packet0, 0, 'OpusHead')) {
      return OggCodec.opus;
    }
    return null;
  }

  static bool _isCommentPacket(OggCodec codec, Uint8List packet) {
    return switch (codec) {
      OggCodec.vorbis =>
        packet.length >= 7 &&
            packet[0] == 0x03 &&
            _asciiEquals(packet, 1, 'vorbis'),
      OggCodec.opus => _asciiEquals(packet, 0, 'OpusTags'),
    };
  }

  static bool _isVorbisSetupPacket(Uint8List packet) =>
      packet.length >= 7 &&
      packet[0] == 0x05 &&
      _asciiEquals(packet, 1, 'vorbis');

  static String? _readVendor(OggCodec codec, Uint8List packet) {
    return switch (codec) {
      OggCodec.vorbis => _readVendorAfter(packet, 7),
      OggCodec.opus => _readVendorAfter(packet, 8),
    };
  }

  static String? _readVendorAfter(Uint8List packet, int offset) {
    if (packet.length < offset + 4) return null;
    final length = _readUint32LE(packet, offset);
    final start = offset + 4;
    if (length <= 0 || start + length > packet.length) return null;
    return utf8.decode(
      Uint8List.sublistView(packet, start, start + length),
      allowMalformed: true,
    );
  }

  static Uint8List _buildCommentPacket(
    OggCodec codec,
    Song song,
    String? originalVendor, {
    List<int>? coverBytes,
  }) {
    final builder = BytesBuilder(copy: false);
    switch (codec) {
      case OggCodec.vorbis:
        builder.add([0x03]);
        builder.add(utf8.encode('vorbis'));
      case OggCodec.opus:
        builder.add(utf8.encode('OpusTags'));
    }
    _writeVorbisCommentBody(
      builder,
      originalVendor ?? 'Crossonic',
      vorbisTagComments(song, coverBytes: coverBytes),
    );
    if (codec == OggCodec.vorbis) {
      builder.addByte(0x01);
    }
    return builder.takeBytes();
  }

  static List<_OggPage> _commentPages(
    Uint8List packet,
    int serial, {
    bool isEos = false,
  }) {
    final lacing = <int>[];
    var remaining = packet.length;
    while (remaining >= 255) {
      lacing.add(255);
      remaining -= 255;
    }
    lacing.add(remaining);

    final pages = <_OggPage>[];
    var payloadOffset = 0;
    var lacingIndex = 0;
    var first = true;
    while (lacingIndex < lacing.length) {
      final segmentStart = lacingIndex;
      var payloadLength = 0;
      while (lacingIndex < lacing.length &&
          (lacingIndex - segmentStart) < 255) {
        final value = lacing[lacingIndex];
        payloadLength += value;
        lacingIndex++;
        if (value < 255) break;
      }
      final isLastPage = lacingIndex >= lacing.length;
      final headerType =
          (first ? 0x00 : 0x01) | (isLastPage && isEos ? 0x04 : 0x00);
      pages.add(
        _OggPage(
          headerType: headerType,
          granuleBytes: isLastPage ? _granuleZero : _granuleContinuation,
          serial: serial,
          lacing: lacing.sublist(segmentStart, lacingIndex),
          payload: Uint8List.sublistView(
            packet,
            payloadOffset,
            payloadOffset + payloadLength,
          ),
        ),
      );
      payloadOffset += payloadLength;
      first = false;
    }
    return pages;
  }

  static Uint8List _withSequenceAndCrc(_OggPage page, int sequence) {
    final builder = BytesBuilder(copy: false);
    builder.add([0x4F, 0x67, 0x67, 0x53, 0x00, page.headerType]);
    builder.add(page.granuleBytes);
    _writeUint32LE(builder, page.serial);
    _writeUint32LE(builder, sequence);
    _writeUint32LE(builder, 0);
    builder.addByte(page.lacing.length);
    builder.add(page.lacing);
    builder.add(page.payload);

    final bytes = builder.takeBytes();
    final crc = oggCrc32(bytes);
    _putUint32LE(bytes, 22, crc);
    return bytes;
  }

  static List<_OggPage> _parsePages(Uint8List data) {
    final pages = <_OggPage>[];
    var offset = 0;
    final partial = BytesBuilder(copy: false);
    var completedPackets = 0;
    // Only the first 3 packets can be Vorbis/Opus headers; once we pass packet
    // 3 we keep raw page payloads zero-copy without reconstructing packets.
    const maxHeaderPackets = 4;

    while (offset + 27 <= data.length) {
      if (!_asciiEquals(data, offset, 'OggS')) {
        throw const FormatException('Ogg page capture pattern missing');
      }
      final headerType = data[offset + 5];
      final granuleBytes = Uint8List.sublistView(data, offset + 6, offset + 14);
      final serial = _readUint32LE(data, offset + 14);
      final segmentCount = data[offset + 26];
      final lacingStart = offset + 27;
      if (lacingStart + segmentCount > data.length) {
        throw const FormatException('Truncated Ogg page header');
      }
      final lacing = Uint8List.sublistView(
        data,
        lacingStart,
        lacingStart + segmentCount,
      );
      var payloadLength = 0;
      for (var i = 0; i < lacing.length; i++) {
        payloadLength += lacing[i];
      }
      final payloadStart = lacingStart + segmentCount;
      final payloadEnd = payloadStart + payloadLength;
      if (payloadEnd > data.length) {
        throw const FormatException('Truncated Ogg page payload');
      }
      final payload = Uint8List.sublistView(data, payloadStart, payloadEnd);

      final page = _OggPage(
        headerType: headerType,
        granuleBytes: granuleBytes,
        serial: serial,
        lacing: lacing,
        payload: payload,
      );
      page.startIndex = completedPackets;
      if (completedPackets < maxHeaderPackets) {
        var position = 0;
        for (final value in lacing) {
          partial.add(Uint8List.sublistView(payload, position, position + value));
          position += value;
          if (value < 255) {
            page.packets.add(partial.takeBytes());
          }
        }
        completedPackets += page.packets.length;
      }
      pages.add(page);
      offset = payloadEnd;
    }
    return pages;
  }
}

class _OggPage {
  _OggPage({
    required this.headerType,
    required this.granuleBytes,
    required this.serial,
    required this.lacing,
    required this.payload,
  });

  final int headerType;
  final Uint8List granuleBytes;
  final int serial;
  final List<int> lacing;
  final Uint8List payload;
  int startIndex = 0;
  final List<Uint8List> packets = [];
}

/// Pure-Dart MP4 / M4A `ilst` + `covr` atom writer, updating `stco`/`co64`
/// chunk offsets whenever `moov` sits before `mdat`.
class Mp4BytesWriter {
  const Mp4BytesWriter();

  static const _chunkContainers = {
    'moov',
    'trak',
    'mdia',
    'minf',
    'stbl',
    'edts',
    'dinf',
    'mvex',
    'moof',
    'traf',
  };

  Uint8List writeBytes(Uint8List data, Song song, {List<int>? coverBytes}) {
    final boxes = _parseBoxes(data);
    if (boxes.isEmpty) {
      throw const FormatException('Not an MP4 stream');
    }

    int? mdatStart;
    for (final box in boxes) {
      if (box.type == 'mdat') {
        mdatStart = box.start;
        break;
      }
    }

    final ilstPayload = _buildIlstPayload(song, coverBytes: coverBytes);
    final updated = <int, Uint8List>{};
    var moovDeltaBeforeMdat = 0;

    for (var i = 0; i < boxes.length; i++) {
      final box = boxes[i];
      if (box.type != 'moov') continue;
      final newPayload = _replaceOrAppendBox(
        box.payload,
        'udta',
        (udta) => _replaceOrAppendBox(
          udta,
          'meta',
          (meta) => _rewriteMeta(meta, ilstPayload),
          () => _buildFreshMeta(ilstPayload),
        ),
        () => _box('meta', _buildFreshMeta(ilstPayload)),
      );
      updated[i] = newPayload;
      if (mdatStart != null && box.start < mdatStart) {
        moovDeltaBeforeMdat += _boxSize(newPayload.length) - box.totalSize;
      }
    }
    if (updated.isEmpty) {
      throw const FormatException('MP4 file has no moov box');
    }

    final out = BytesBuilder(copy: false);
    for (var i = 0; i < boxes.length; i++) {
      final box = boxes[i];
      if (box.type == 'moov') {
        var payload = updated[i]!;
        if (mdatStart != null &&
            box.start < mdatStart &&
            moovDeltaBeforeMdat != 0) {
          payload = _adjustChunkOffsets(
            payload,
            moovDeltaBeforeMdat,
            box.start + box.totalSize,
          );
        }
        out.add(_box('moov', payload));
      } else {
        // Preserve untouched top-level boxes verbatim (keeps 64-bit largesize
        // headers and avoids copying mdat payload bytes through _box).
        out.add(Uint8List.sublistView(data, box.start, box.start + box.totalSize));
      }
    }
    return out.takeBytes();
  }

  static Uint8List _replaceOrAppendBox(
    Uint8List container,
    String targetType,
    Uint8List Function(Uint8List existingPayload) rewrite,
    Uint8List Function() create,
  ) {
    final children = _parseBoxes(container);
    final out = BytesBuilder(copy: false);
    var wrote = false;
    for (final child in children) {
      if (child.type == targetType) {
        out.add(_box(targetType, rewrite(child.payload)));
        wrote = true;
      } else {
        out.add(_box(child.type, child.payload));
      }
    }
    if (!wrote) {
      out.add(_box(targetType, create()));
    }
    return out.takeBytes();
  }

  static Uint8List _rewriteMeta(Uint8List metaPayload, Uint8List ilstPayload) {
    final hasFullBoxPrefix = _metaHasFullBoxPrefix(metaPayload);
    final headerPrefix = hasFullBoxPrefix
        ? Uint8List.sublistView(metaPayload, 0, 4)
        : Uint8List(0);
    final body = hasFullBoxPrefix
        ? Uint8List.sublistView(metaPayload, 4)
        : metaPayload;
    final children = _parseBoxes(body);
    final out = BytesBuilder(copy: false)..add(headerPrefix);
    var wroteHdlr = false;
    var wroteIlst = false;
    for (final child in children) {
      if (child.type == 'hdlr') wroteHdlr = true;
      if (child.type == 'ilst') {
        out.add(_box('ilst', ilstPayload));
        wroteIlst = true;
      } else {
        out.add(_box(child.type, child.payload));
      }
    }
    if (!wroteHdlr) {
      out.add(_buildMdirHdlr());
    }
    if (!wroteIlst) {
      out.add(_box('ilst', ilstPayload));
    }
    return out.takeBytes();
  }

  static bool _metaHasFullBoxPrefix(Uint8List payload) {
    if (payload.length < 12) return false;
    final size = _readUint32BE(payload, 4);
    if (size >= 8 && 4 + size <= payload.length) {
      final isAscii =
          payload[8] >= 0x20 &&
          payload[9] >= 0x20 &&
          payload[10] >= 0x20 &&
          payload[11] >= 0x20;
      if (isAscii) return true;
    }
    return false;
  }

  static Uint8List _buildFreshMeta(Uint8List ilstPayload) {
    final out = BytesBuilder(copy: false)
      ..add(const [0, 0, 0, 0]) // full-box version + flags
      ..add(_buildMdirHdlr())
      ..add(_box('ilst', ilstPayload));
    return out.takeBytes();
  }

  static Uint8List _buildMdirHdlr() {
    final payload = BytesBuilder(copy: false)
      ..add(const [0, 0, 0, 0]) // version + flags
      ..add(const [0, 0, 0, 0]) // predefined
      ..add(latin1.encode('mdir'))
      ..add(latin1.encode('appl'))
      ..add(const [0, 0, 0, 0, 0, 0, 0, 0, 0]); // reserved + empty name
    return _box('hdlr', payload.takeBytes());
  }

  static Uint8List _buildIlstPayload(Song song, {List<int>? coverBytes}) {
    final out = BytesBuilder(copy: false);
    _addTextAtom(out, '\xA9nam', song.title);
    _addTextAtom(out, '\xA9ART', song.displayArtist);
    if (song.album != null) {
      _addTextAtom(out, '\xA9alb', song.album!.name);
    }
    if (song.artists.isNotEmpty) {
      _addTextAtom(out, 'aART', song.artists.first.name);
    }
    final year = _yearOf(song);
    if (year != null) {
      _addTextAtom(out, '\xA9day', year.toString());
    }
    if (song.genres.isNotEmpty) {
      _addTextAtom(out, '\xA9gen', song.genres.first);
    }
    if (song.trackNr != null) {
      final n = song.trackNr!;
      final data = Uint8List.fromList([
        0,
        0,
        (n >> 8) & 0xFF,
        n & 0xFF,
        0,
        0,
        0,
        0,
      ]);
      out.add(_box('trkn', _dataBox(0, data)));
    }
    if (song.discNr != null) {
      final n = song.discNr!;
      final data = Uint8List.fromList([0, 0, (n >> 8) & 0xFF, n & 0xFF, 0, 0]);
      out.add(_box('disk', _dataBox(0, data)));
    }
    if (coverBytes != null && coverBytes.isNotEmpty) {
      final normalized = normalizeCoverJpeg(coverBytes);
      final dataType = _isPng(normalized) ? 14 : 13;
      out.add(_box('covr', _dataBox(dataType, normalized)));
    }
    return out.takeBytes();
  }

  static void _addTextAtom(BytesBuilder out, String type, String value) {
    if (value.isEmpty) return;
    out.add(_box(type, _dataBox(1, Uint8List.fromList(utf8.encode(value)))));
  }

  static Uint8List _dataBox(int dataType, Uint8List value) {
    final payload = BytesBuilder(copy: false);
    _writeUint32BE(payload, dataType);
    _writeUint32BE(payload, 0); // locale
    payload.add(value);
    return _box('data', payload.takeBytes());
  }

  static Uint8List _adjustChunkOffsets(
    Uint8List containerPayload,
    int delta,
    int threshold,
  ) {
    final children = _parseBoxes(containerPayload);
    final out = BytesBuilder(copy: false);
    for (final child in children) {
      if ((child.type == 'stco' || child.type == 'co64') &&
          child.payload.length >= 8) {
        out.add(
          _box(
            child.type,
            _adjustOffsetTable(
              child.payload,
              is64Bit: child.type == 'co64',
              delta: delta,
              threshold: threshold,
            ),
          ),
        );
      } else if (_chunkContainers.contains(child.type)) {
        out.add(
          _box(
            child.type,
            _adjustChunkOffsets(child.payload, delta, threshold),
          ),
        );
      } else {
        out.add(_box(child.type, child.payload));
      }
    }
    return out.takeBytes();
  }

  static Uint8List _adjustOffsetTable(
    Uint8List payload, {
    required bool is64Bit,
    required int delta,
    required int threshold,
  }) {
    final copy = Uint8List.fromList(payload);
    final count = _readUint32BE(copy, 4);
    final stride = is64Bit ? 8 : 4;
    for (var i = 0; i < count && 8 + (i + 1) * stride <= copy.length; i++) {
      final pos = 8 + i * stride;
      if (is64Bit) {
        final current = _readUint64BE(copy, pos);
        if (current >= threshold) {
          _putUint64BE(copy, pos, current + delta);
        }
      } else {
        final current = _readUint32BE(copy, pos);
        if (current >= threshold) {
          _putUint32BE(copy, pos, current + delta);
        }
      }
    }
    return copy;
  }

  static List<_Mp4Box> _parseBoxes(Uint8List data) {
    final boxes = <_Mp4Box>[];
    var offset = 0;
    while (offset + 8 <= data.length) {
      final rawSize = _readUint32BE(data, offset);
      final type = latin1.decode(
        Uint8List.sublistView(data, offset + 4, offset + 8),
      );
      int headerSize = 8;
      int totalSize = rawSize;
      if (rawSize == 0) {
        totalSize = data.length - offset;
      } else if (rawSize == 1) {
        if (offset + 16 > data.length) {
          throw const FormatException('Truncated 64-bit MP4 box');
        }
        totalSize = _readUint64BE(data, offset + 8);
        headerSize = 16;
      }
      if (totalSize < headerSize || offset + totalSize > data.length) {
        throw const FormatException('MP4 box extends beyond buffer');
      }
      boxes.add(
        _Mp4Box(
          start: offset,
          totalSize: totalSize,
          type: type,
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

  static int _boxSize(int payloadLength) {
    final total32 = payloadLength + 8;
    return total32 <= 0xFFFFFFFF ? total32 : payloadLength + 16;
  }

  static Uint8List _box(String type, Uint8List payload) {
    final out = BytesBuilder(copy: false);
    final total32 = payload.length + 8;
    if (total32 <= 0xFFFFFFFF) {
      _writeUint32BE(out, total32);
      out.add(latin1.encode(type));
    } else {
      final total64 = payload.length + 16;
      final hi = total64 ~/ 0x100000000;
      final lo = total64 - hi * 0x100000000;
      _writeUint32BE(out, 1);
      out.add(latin1.encode(type));
      _writeUint32BE(out, hi);
      _writeUint32BE(out, lo);
    }
    out.add(payload);
    return out.takeBytes();
  }
}

class _Mp4Box {
  const _Mp4Box({
    required this.start,
    required this.totalSize,
    required this.type,
    required this.payload,
  });

  final int start;
  final int totalSize;
  final String type;
  final Uint8List payload;
}

/// 256-entry lookup table for Ogg CRC-32 (polynomial 0x04C11DB7, non-reflected).
final Uint32List _oggCrcTable = () {
  final table = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var crc = i << 24;
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 0x80000000) != 0) {
        crc = ((crc << 1) ^ 0x04C11DB7) & 0xFFFFFFFF;
      } else {
        crc = (crc << 1) & 0xFFFFFFFF;
      }
    }
    table[i] = crc;
  }
  return table;
}();

/// The Ogg CRC-32 used for page checksums.
int oggCrc32(List<int> bytes) {
  var crc = 0;
  for (var i = 0; i < bytes.length; i++) {
    final index = ((crc >> 24) ^ bytes[i]) & 0xFF;
    crc = ((crc << 8) ^ _oggCrcTable[index]) & 0xFFFFFFFF;
  }
  return crc;
}

bool _asciiEquals(List<int> data, int offset, String value) {
  if (data.length < offset + value.length) return false;
  for (var i = 0; i < value.length; i++) {
    if (data[offset + i] != value.codeUnitAt(i)) return false;
  }
  return true;
}

int _readUint32LE(List<int> data, int offset) =>
    data[offset] |
    (data[offset + 1] << 8) |
    (data[offset + 2] << 16) |
    (data[offset + 3] << 24);

int _readUint32BE(List<int> data, int offset) =>
    ((data[offset] & 0xFF) << 24) |
    ((data[offset + 1] & 0xFF) << 16) |
    ((data[offset + 2] & 0xFF) << 8) |
    (data[offset + 3] & 0xFF);

// Uses multiplication instead of 64-bit shifts so web JS builds preserve up to
// 53-bit offsets cleanly.
int _readUint64BE(List<int> data, int offset) {
  final hi = _readUint32BE(data, offset);
  final lo = _readUint32BE(data, offset + 4);
  return hi * 0x100000000 + lo;
}

void _putUint32LE(Uint8List data, int offset, int value) {
  data[offset] = value & 0xFF;
  data[offset + 1] = (value >> 8) & 0xFF;
  data[offset + 2] = (value >> 16) & 0xFF;
  data[offset + 3] = (value >> 24) & 0xFF;
}

void _putUint32BE(Uint8List data, int offset, int value) {
  data[offset] = (value >> 24) & 0xFF;
  data[offset + 1] = (value >> 16) & 0xFF;
  data[offset + 2] = (value >> 8) & 0xFF;
  data[offset + 3] = value & 0xFF;
}

void _putUint64BE(Uint8List data, int offset, int value) {
  final hi = value ~/ 0x100000000;
  final lo = value - hi * 0x100000000;
  _putUint32BE(data, offset, hi);
  _putUint32BE(data, offset + 4, lo);
}

void _writeUint32LE(BytesBuilder builder, int value) {
  builder.add([
    value & 0xFF,
    (value >> 8) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 24) & 0xFF,
  ]);
}

void _writeUint32BE(BytesBuilder builder, int value) {
  builder.add([
    (value >> 24) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 8) & 0xFF,
    value & 0xFF,
  ]);
}
