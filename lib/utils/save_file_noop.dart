/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:typed_data';

import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';

// No browser to hand a file to: native saves bytes through the platform's
// own save dialog (the same shape as the log export in the settings), and
// the offline download library keeps its own files untouched.
bool saveFile(String url, String filename) => false;

// No URL save path outside the browser: the native flow streams through a
// temp file and the platform save dialog (SongDownloader.downloadToFile).
Future<Result<void>> saveUrlToDisk({
  required String url,
  required String filename,
  required String mimeType,
  DownloadProgress? onProgress,
  DownloadCancellation? cancellation,
}) async {
  return const Result.error(
    AppException("Saving files is not supported on this platform"),
  );
}

Future<Result<String>> saveBytesToDisk({
  required String filename,
  required String mimeType,
  required Uint8List bytes,
}) async {
  if (Platform.isAndroid || Platform.isIOS) {
    // the Storage Access Framework takes the bytes directly and needs no
    // storage permission; it answers with the saved content URI
    final saved = await FilePicker.saveFile(
      dialogTitle: "Save",
      fileName: filename,
      bytes: bytes,
      mimeType: mimeType,
    );
    if (saved == null) {
      return const Result.error(CanceledException());
    }
    return Result.ok(saved.toString());
  }
  final location = await getSaveLocation(
    suggestedName: filename,
    confirmButtonText: "Save",
  );
  if (location == null) {
    return const Result.error(CanceledException());
  }
  // the bytes come from a temp file that may sit on a different filesystem,
  // so the save is a copy, never a rename
  await File(location.path).writeAsBytes(bytes);
  return Result.ok(location.path);
}
