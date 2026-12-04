/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:path/path.dart' as path;

/// Validates a folder the user asked the sync to store files in, and creates it
/// when it is missing. Returns the normalized absolute path, or an
/// [AppException] naming exactly what is wrong, which is the message the
/// settings page shows.
///
/// [androidBase] is the only tree an Android app can write to without a
/// storage permission (its own external files dir); it is null on every other
/// platform, where a folder anywhere on the filesystem is fine. Creating a
/// directory does not prove it is writable — a folder owned by another user
/// on a mounted drive is created by nobody and refuses our writes — so the
/// probe file is what answers "permissions", and it is deleted again.
Future<Result<String>> validateSyncFolder(
  String requested, {
  String? androidBase,
}) async {
  final trimmed = requested.trim();
  if (trimmed.isEmpty) {
    return const Result.error(AppException("Enter a folder path"));
  }
  if (!path.isAbsolute(trimmed)) {
    return Result.error(AppException("'$trimmed' is not a full path"));
  }
  final dir = path.normalize(trimmed);
  if (androidBase != null &&
      !path.equals(dir, androidBase) &&
      !path.isWithin(androidBase, dir)) {
    return Result.error(
      AppException(
        "On this device the folder must be inside $androidBase - the app can only write there.",
      ),
    );
  }
  if (File(dir).existsSync()) {
    return Result.error(AppException("'$dir' is a file, not a folder"));
  }
  try {
    Directory(dir).createSync(recursive: true);
  } on Exception catch (e) {
    return Result.error(AppException("Cannot create '$dir': ${e.toString()}"));
  }
  final probe = File(path.join(dir, ".crossonic-write-probe"));
  try {
    probe.writeAsStringSync("");
    probe.deleteSync();
  } on Exception catch (e) {
    return Result.error(
      AppException("Cannot write to '$dir': ${e.toString()}"),
    );
  }
  return Result.ok(dir);
}

/// Moves the files of the old sync folder to the new one. Library files are
/// named by song id, so moving them by name keeps the sync's own records
/// pointing at the right file and the new pass finds them as downloaded.
/// Subdirectories are left where they are: the app writes only files.
///
/// [owned] is the songs of the offline library. A folder the user picked may
/// already hold their own files (a music folder is the obvious pick), and those
/// are none of the app's business: only a file whose name is a song id of
/// [owned] is moved, everything else stays exactly where it is.
///
/// A rename across filesystems (a folder on a mounted drive) throws, so the
/// file is copied and the original deleted. A file that cannot be moved at all
/// is counted as failed and left in the old folder; the next sync pass
/// re-downloads it into the new one, so the library is never silently short a
/// file.
Future<({int moved, int failed})> moveSyncLibraryFiles(
  String from,
  String to,
  Iterable<String> owned,
) async {
  var moved = 0;
  var failed = 0;
  if (path.equals(from, to) || !Directory(from).existsSync()) {
    return (moved: 0, failed: 0);
  }
  final library = owned.toSet();
  for (final entry in Directory(from).listSync()) {
    if (entry is! File) continue;
    final name = path.basename(entry.path);
    final id = songIdFromFlatFilename(name);
    // not a file the app wrote: the folder is the user's, not the library's
    if (!library.contains(id) && !library.contains(name)) continue;
    final target = path.join(to, name);
    try {
      entry.renameSync(target);
      moved++;
    } on Exception catch (_) {
      try {
        File(entry.path).copySync(target);
        File(entry.path).deleteSync();
        moved++;
      } on Exception catch (_) {
        failed++;
      }
    }
  }
  return (moved: moved, failed: failed);
}
