/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crossonic/data/repositories/local_library/tag_bytes_writer.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Hidden directory name inside the app's private support directory where
/// synced offline audio files are stored as flat `<sha256>.<ext>` files.
const hiddenSyncDirName = '.sync';

/// Empty marker file placed inside [hiddenSyncDirName] so Android MediaStore
/// and gallery apps never scan or index synced files.
const nomediaFileName = '.nomedia';

/// Supplies cover bytes for a cover id. Returns null when no art is available.
typedef CoverBytesLoader = Future<List<int>?> Function(String coverId);

/// Deterministic, filesystem-safe hash filename stem for [songId].
String syncHashFor(String songId) =>
    sha256.convert(utf8.encode(songId)).toString();

/// Staging filename for an in-flight download of [songId].
String syncStagingFilename(String songId) => '${syncHashFor(songId)}.part';

/// Ensures [dir] exists and contains a `.nomedia` marker file.
///
/// Uses synchronous directory/file ops because it is tiny (2 syscalls) and may
/// be called inside widget tests where real async `dart:io` starves fake-async.
void ensureHiddenSyncDirSync(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) {
    directory.createSync(recursive: true);
  }
  final nomedia = File(p.join(dir, nomediaFileName));
  if (!nomedia.existsSync()) {
    nomedia.writeAsBytesSync(const []);
  }
}

/// Async alias kept for callers awaiting setup.
Future<void> ensureHiddenSyncDir(String dir) async =>
    ensureHiddenSyncDirSync(dir);

/// Writes [source] into [dir] as `<sha256(songId)><ext>`, embedding [song]'s
/// metadata and optional [coverBytes] atomically via a temporary sibling file.
///
/// On native builds the file read, tag/cover encoding, and atomic write run
/// inside [Isolate.run] so large FLAC/Ogg files never stall the UI isolate.
/// If tag embedding fails on an unusual stream, the raw audio bytes are stored
/// instead of losing the download.
Future<String> writeAtomicSyncedFile({
  required String dir,
  required String songId,
  required File source,
  Song? song,
  List<int>? coverBytes,
}) async {
  ensureHiddenSyncDirSync(dir);
  final hash = syncHashFor(songId);
  final sourcePath = source.path;
  final coverList = coverBytes == null ? null : Uint8List.fromList(coverBytes);

  final finalPath = kIsWeb
      ? _writeSyncedFileIsolate(dir, hash, sourcePath, song, coverList)
      : await Isolate.run(
          () => _writeSyncedFileIsolate(dir, hash, sourcePath, song, coverList),
        );

  // Probe only the other known audio extensions for this hash (O(1) instead of
  // scanning the entire .sync directory).
  final writtenExt = p.extension(finalPath);
  for (final ext in taggedAudioExtensions) {
    if (ext == writtenExt) continue;
    final stale = File(p.join(dir, '$hash$ext'));
    try {
      if (await stale.exists()) {
        await stale.delete();
      }
    } catch (e, st) {
      Log.warn("failed to delete stale synced file ${stale.path}", e: e, st: st);
    }
  }

  return finalPath;
}

String _writeSyncedFileIsolate(
  String dir,
  String hash,
  String sourcePath,
  Song? song,
  Uint8List? coverBytes,
) {
  final rawBytes = File(sourcePath).readAsBytesSync();
  final ext = detectAudioExtensionFromBytes(rawBytes);
  Uint8List outBytes = rawBytes;
  if (song != null) {
    try {
      outBytes = embedSongTagsBytes(
        rawBytes,
        song,
        extension: ext,
        coverBytes: coverBytes,
      );
    } catch (_) {
      outBytes = rawBytes;
    }
  }

  final finalPath = p.join(dir, '$hash$ext');
  final tmpFile = File(
    p.join(dir, '$hash.${DateTime.now().microsecondsSinceEpoch}.tmp'),
  );
  try {
    tmpFile.writeAsBytesSync(outBytes, flush: true);
    tmpFile.renameSync(finalPath);
  } catch (_) {
    if (tmpFile.existsSync()) {
      try {
        tmpFile.deleteSync();
      } catch (_) {}
    }
    rethrow;
  }
  return finalPath;
}

/// Deletes crash-orphaned `*.tmp` staging files inside the hidden sync
/// directory [dir]. Call only when no atomic write is in flight (such as
/// startup reconciliation).
int sweepOrphanSyncTmpFiles(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return 0;
  var removed = 0;
  for (final entity in directory.listSync()) {
    if (entity is! File) continue;
    if (!p.basename(entity.path).endsWith('.tmp')) continue;
    try {
      entity.deleteSync();
      removed++;
    } catch (_) {}
  }
  return removed;
}

/// Scans the flat hidden sync directory [dir] and returns `hash -> path` for
/// every finalized synced file, ignoring `.nomedia`, `.part`, `.tmp`, and
/// directories.
Map<String, String> scanSyncedHashFiles(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const {};
  final result = <String, String>{};
  for (final entity in directory.listSync()) {
    if (entity is! File) continue;
    final name = p.basename(entity.path);
    if (name == nomediaFileName ||
        name.startsWith('.') ||
        name.endsWith('.part') ||
        name.endsWith('.tmp')) {
      continue;
    }
    final dot = name.indexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    if (stem.isEmpty) continue;
    result[stem] = entity.path;
  }
  return result;
}
