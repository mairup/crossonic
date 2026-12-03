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

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';

/// Writes a [Song]'s metadata into a copy of an audio file.
abstract class MetadataWriter {
  /// Reads [source], writes a fully tagged copy to [destination] and leaves
  /// [source] untouched.
  ///
  /// [extension] (a leading dot, e.g. `.mp3`) is authoritative over the song
  /// when the caller knows the format from the download; it wins over
  /// [Song.suffix] and [Song.contentType] exactly like the sync layout does.
  void write(File source, File destination, Song song, {String? extension});
}

/// An [MetadataWriter] that embeds tags into the audio containers the sync
/// stores.
///
/// The server streams carry no metadata, so every file the offline sync saves
/// gets its tags written here. mp3, flac and m4a use the writers from
/// `package:audio_metadata_reader`; ogg and opus are rewritten by
/// [OggCommentWriter] because that package has no Ogg writer. Formats without
/// a writer are copied byte-for-byte.
class EmbeddingMetadataWriter implements MetadataWriter {
  const EmbeddingMetadataWriter();

  /// File suffixes the server may report for the formats handled here.
  static const _knownSuffixes = {'mp3', 'flac', 'ogg', 'opus', 'm4a', 'mp4'};

  @override
  void write(File source, File destination, Song song, {String? extension}) {
    final format = _format(extension, song);
    switch (format) {
      case 'mp3':
        Id3v4Writer().writeContents(source, destination, _mp3Metadata(song));
      case 'flac':
        const FlacCommentWriter().write(source, destination, song);
      case 'm4a' || 'mp4':
        Mp4Writer().writeContents(source, destination, _mp4Metadata(song));
      case 'ogg' || 'opus':
        const OggCommentWriter().write(source, destination, song);
      default:
        source.copySync(destination.path);
    }
  }

  static String _format(String? extension, Song song) {
    if (extension != null && extension.isNotEmpty) {
      return _stripDot(extension);
    }
    final suffix = song.suffix?.trim().toLowerCase();
    if (suffix != null && _knownSuffixes.contains(suffix)) return suffix;
    return _fromContentType(song.contentType) ?? _stripDot(extension ?? '');
  }

  static String _stripDot(String value) => value.startsWith('.')
      ? value.substring(1).toLowerCase()
      : value.toLowerCase();

  static String? _fromContentType(String? contentType) {
    final normalized = contentType?.split(';').first.trim().toLowerCase();
    switch (normalized) {
      case 'audio/opus':
        return 'opus';
      case 'audio/ogg':
        return 'ogg';
      case 'audio/mp4':
        return 'm4a';
      case 'audio/mpeg' || 'audio/mp3' || 'audio/x-mpeg' || 'audio/mpeg3':
        return 'mp3';
      case 'audio/flac' || 'audio/x-flac':
        return 'flac';
      default:
        return null;
    }
  }

  static int? _year(Song song) =>
      song.releaseDate?.year ?? song.originalDate?.year;

  static String? _firstArtist(Song song) =>
      song.artists.isEmpty ? null : song.artists.first.name;

  static Mp3Metadata _mp3Metadata(Song song) {
    final metadata = Mp3Metadata();
    metadata.songName = song.title;
    metadata.leadPerformer = song.displayArtist;
    metadata.album = song.album?.name;
    metadata.bandOrOrchestra = _firstArtist(song);
    metadata.trackNumber = song.trackNr;
    metadata.discNumber = song.discNr;
    // The ID3v2.4 writer emits TPOS from partOfSet only; discNumber alone
    // reaches no frame. The reader maps TPOS back to discNumber.
    if (song.discNr != null) metadata.partOfSet = song.discNr.toString();
    metadata.year = _year(song);
    metadata.genres = [...song.genres];
    return metadata;
  }

  static Mp4Metadata _mp4Metadata(Song song) {
    final year = _year(song);
    return Mp4Metadata(
      title: song.title,
      artist: song.displayArtist,
      album: song.album?.name,
      year: year == null ? null : DateTime(year),
      trackNumber: song.trackNr,
      discNumber: song.discNr,
      genre: song.genres.isEmpty ? null : song.genres.first,
    );
  }
}

/// The Vorbis-comment fields the sync writes, shared by FLAC and Ogg/Opus.
///
/// One `NAME=value` string per non-empty field, in the conventional order.
List<String> vorbisTagComments(Song song) {
  final year = song.releaseDate?.year ?? song.originalDate?.year;
  final albumArtist = song.artists.isEmpty
      ? song.displayArtist
      : song.artists.first.name;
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
  ];
}

/// Rewrites the Vorbis comment block of a FLAC stream, preserving the
/// STREAMINFO and every other metadata block and the audio frames verbatim.
///
/// `package:audio_metadata_reader`'s FlacWriter writes a fixed comment list
/// that has no `DISCNUMBER`, so a multi-disc album would lose its disc number
/// in the tags. This writer builds the block from [vorbisTagComments] instead,
/// which keeps every field the layout and the third-party players need.
class FlacCommentWriter {
  const FlacCommentWriter();

  static const _marker = [0x66, 0x4C, 0x61, 0x43]; // "fLaC"
  static const _streamInfo = 0;
  static const _vorbisComment = 4;

  /// Reads [source] and writes it to [destination] with the comment block
  /// replaced. Throws a [FormatException] when [source] is not a FLAC stream.
  void write(File source, File destination, Song song) {
    final data = Uint8List.fromList(source.readAsBytesSync());
    if (data.length < 4 ||
        data[0] != _marker[0] ||
        data[1] != _marker[1] ||
        data[2] != _marker[2] ||
        data[3] != _marker[3]) {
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
      blocks.add(_FlacBlock(type, data.sublist(start, end)));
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
    final audio = data.sublist(offset);

    final commentBlock = _FlacBlock(_vorbisComment, _commentPayload(song));
    final output = <_FlacBlock>[];
    var inserted = false;
    for (final block in blocks) {
      if (block.type == _vorbisComment) {
        if (!inserted) {
          output.add(commentBlock);
          inserted = true;
        }
        continue;
      }
      output.add(block);
    }
    if (!inserted) output.add(commentBlock);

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
    destination.writeAsBytesSync(builder.takeBytes());
  }

  static Uint8List _commentPayload(Song song) {
    final vendor = utf8.encode('Crossonic');
    final comments = vorbisTagComments(song).map(utf8.encode).toList();
    final builder = BytesBuilder(copy: false);
    _writeUint32LE(builder, vendor.length);
    builder.add(vendor);
    _writeUint32LE(builder, comments.length);
    for (final comment in comments) {
      _writeUint32LE(builder, comment.length);
      builder.add(comment);
    }
    return builder.takeBytes();
  }
}

/// One FLAC metadata block: its type and payload bytes.
class _FlacBlock {
  _FlacBlock(this.type, this.data);

  final int type;
  final Uint8List data;
}

/// The codec carried by an Ogg stream.
enum OggCodec {
  /// Xiph Vorbis (`\x01vorbis`).
  vorbis,

  /// Opus (`OpusHead`), whose tags are stored in an `OpusTags` packet.
  opus,
}

/// Rewrites the comment packet of an Ogg Vorbis or Opus stream, preserving
/// every other header packet (including Vorbis's setup header) and all audio
/// pages byte-for-byte.
///
/// Ogg is a sequence of pages. Packet 0 identifies the codec, packet 1 carries
/// the comments (Vorbis comment header for Vorbis, `OpusTags` for Opus), and
/// Vorbis adds a packet 2 setup header (`\x05vorbis`) that commonly shares a
/// page with the comment packet. The header section from the start of the
/// comment packet through the final header packet is re-packetized so only the
/// comment packet changes, and subsequent audio pages are copied with only
/// their sequence number and CRC recomputed.
class OggCommentWriter {
  const OggCommentWriter();

  /// Reads [source], writes [song]'s tags into the comment packet and stores
  /// the result at [destination]. [source] is never modified.
  ///
  /// Throws a [FormatException] when [source] is not a Vorbis/Opus Ogg stream
  /// or has no comment packet.
  void write(File source, File destination, Song song) {
    final data = Uint8List.fromList(source.readAsBytesSync());
    final pages = _parsePages(data);
    if (pages.isEmpty) {
      throw const FormatException('Not an Ogg stream');
    }

    final codec = _detectCodec(pages.first.payload);
    if (codec == null) {
      throw const FormatException('Not a Vorbis or Opus stream');
    }

    // Locate the header span starting at the comment packet through the end of
    // the last header packet (\x05vorbis for Vorbis; OpusTags for Opus).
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
    headerPackets[commentIndex] = _buildCommentPacket(codec, song, vendor);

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

    destination.writeAsBytesSync(builder.takeBytes());
  }

  static OggCodec? _detectCodec(Uint8List packet0) {
    if (packet0.length >= 7 &&
        packet0[0] == 0x01 &&
        _asciiEquals(packet0, 1, 'vorbis')) {
      return OggCodec.vorbis;
    }
    if (packet0.length >= 8 && _asciiEquals(packet0, 0, 'OpusHead')) {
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
      OggCodec.opus =>
        packet.length >= 8 && _asciiEquals(packet, 0, 'OpusTags'),
    };
  }

  static bool _isVorbisSetupPacket(Uint8List packet) =>
      packet.length >= 7 &&
      packet[0] == 0x05 &&
      _asciiEquals(packet, 1, 'vorbis');

  /// Reads the vendor string from [packet] when it is well-formed, else null.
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
      packet.sublist(start, start + length),
      allowMalformed: true,
    );
  }

  /// Builds the new comment packet, copying the vendor string and (for
  /// Vorbis) appending the required framing byte.
  static Uint8List _buildCommentPacket(
    OggCodec codec,
    Song song,
    String? originalVendor,
  ) {
    final vendor = utf8.encode(originalVendor ?? 'Crossonic');
    final comments = vorbisTagComments(song)
        .map((c) => utf8.encode(c))
        .toList();

    final builder = BytesBuilder(copy: false);
    switch (codec) {
      case OggCodec.vorbis:
        builder.add([0x03]);
        builder.add(utf8.encode('vorbis'));
      case OggCodec.opus:
        builder.add(utf8.encode('OpusTags'));
    }
    _writeUint32LE(builder, vendor.length);
    builder.add(vendor);
    _writeUint32LE(builder, comments.length);
    for (final comment in comments) {
      _writeUint32LE(builder, comment.length);
      builder.add(comment);
    }
    if (codec == OggCodec.vorbis) {
      builder.addByte(0x01);
    }
    return builder.takeBytes();
  }

  /// Splits [packet] into lacing values and one or more Ogg pages, each capped
  /// at 255 segments.
  ///
  /// Intermediate pages that do not finish a packet carry granule `-1`; the
  /// final page that completes the header packet carries granule `0`. A packet
  /// whose length is an exact multiple of 255 needs a trailing 0 lacing value.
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
          granule: isLastPage ? 0 : -1,
          serial: serial,
          sequence: 0,
          lacing: lacing.sublist(segmentStart, lacingIndex),
          payload: packet.sublist(payloadOffset, payloadOffset + payloadLength),
        ),
      );
      payloadOffset += payloadLength;
      first = false;
    }
    return pages;
  }

  /// Serializes [page] with [sequence] in its header and a freshly computed
  /// CRC.
  static Uint8List _withSequenceAndCrc(_OggPage page, int sequence) {
    final builder = BytesBuilder(copy: false);
    builder.add([0x4F, 0x67, 0x67, 0x53, 0x00, page.headerType]);
    _writeUint64LE(builder, page.granule);
    _writeUint32LE(builder, page.serial);
    _writeUint32LE(builder, sequence);
    _writeUint32LE(builder, 0);
    builder.addByte(page.lacing.length);
    builder.add(page.lacing);
    builder.add(page.payload);

    final bytes = builder.takeBytes();
    final crc = oggCrc32(bytes);
    bytes[22] = crc & 0xFF;
    bytes[23] = (crc >> 8) & 0xFF;
    bytes[24] = (crc >> 16) & 0xFF;
    bytes[25] = (crc >> 24) & 0xFF;
    return bytes;
  }

  /// Parses [data] into pages.
  ///
  /// Each page records the whole packets it completes. A packet continued from
  /// earlier pages is assembled across the boundary so that the comment packet
  /// can be located by content rather than by a hard-coded page index.
  static List<_OggPage> _parsePages(Uint8List data) {
    final pages = <_OggPage>[];
    var offset = 0;
    // The bytes of a packet that ran past the end of the previous page.
    final partial = BytesBuilder(copy: false);
    // How many whole packets the pages parsed so far have completed; the
    // packet beginning or continuing on the next page has this index.
    var completedPackets = 0;
    while (offset + 27 <= data.length) {
      if (!(data[offset] == 0x4F &&
          data[offset + 1] == 0x67 &&
          data[offset + 2] == 0x67 &&
          data[offset + 3] == 0x53)) {
        throw const FormatException('Ogg page capture pattern missing');
      }
      final headerType = data[offset + 5];
      final granule = _readUint64LE(data, offset + 6);
      final serial = _readUint32LE(data, offset + 14);
      final sequence = _readUint32LE(data, offset + 18);
      final segmentCount = data[offset + 26];
      final lacingStart = offset + 27;
      if (lacingStart + segmentCount > data.length) {
        throw const FormatException('Truncated Ogg page header');
      }
      final lacing = data.sublist(lacingStart, lacingStart + segmentCount);
      final payloadLength = lacing.fold<int>(0, (sum, value) => sum + value);
      final payloadStart = lacingStart + segmentCount;
      final payloadEnd = payloadStart + payloadLength;
      if (payloadEnd > data.length) {
        throw const FormatException('Truncated Ogg page payload');
      }
      final payload = data.sublist(payloadStart, payloadEnd);

      final page = _OggPage(
        headerType: headerType,
        granule: granule,
        serial: serial,
        sequence: sequence,
        lacing: lacing,
        payload: payload,
      );
      page.startIndex = completedPackets;
      var position = 0;
      for (final value in lacing) {
        partial.add(payload.sublist(position, position + value));
        position += value;
        if (value < 255) {
          page.packets.add(partial.takeBytes());
        }
      }
      completedPackets += page.packets.length;
      pages.add(page);
      offset = payloadEnd;
    }
    return pages;
  }
}

/// One parsed Ogg page: its header fields plus the whole packets it ends.
class _OggPage {
  _OggPage({
    required this.headerType,
    required this.granule,
    required this.serial,
    required this.sequence,
    required this.lacing,
    required this.payload,
  });

  final int headerType;
  final int granule;
  final int serial;
  final int sequence;
  final List<int> lacing;
  final Uint8List payload;

  /// The index of the first packet that begins or continues on this page.
  int startIndex = 0;

  /// The whole packets this page completes, in stream order.
  final List<Uint8List> packets = [];
}

/// The Ogg CRC-32 used for page checksums.
///
/// Polynomial 0x04C11DB7, initial value 0, non-reflected: shift left and xor
/// the polynomial whenever the top bit leaves the 32-bit register. The CRC
/// field itself must be zeroed in the byte sequence passed in.
int oggCrc32(List<int> bytes) {
  var crc = 0;
  for (final byte in bytes) {
    crc ^= (byte & 0xFF) << 24;
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 0x80000000) != 0) {
        crc = ((crc << 1) ^ 0x04C11DB7) & 0xFFFFFFFF;
      } else {
        crc = (crc << 1) & 0xFFFFFFFF;
      }
    }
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

int _readUint64LE(List<int> data, int offset) {
  var value = 0;
  for (var i = 7; i >= 0; i--) {
    value = (value << 8) | (data[offset + i] & 0xFF);
  }
  return value;
}

void _writeUint32LE(BytesBuilder builder, int value) {
  builder.add([
    value & 0xFF,
    (value >> 8) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 24) & 0xFF,
  ]);
}

void _writeUint64LE(BytesBuilder builder, int value) {
  for (var i = 0; i < 8; i++) {
    builder.addByte((value >> (8 * i)) & 0xFF);
  }
}
