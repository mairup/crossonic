/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:typed_data';

import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';

// Saving a file straight to the machine is a browser capability: the web
// client hands the URL to the browser's own download handling. Native builds
// have the offline download library instead (see SongDownloader), which owns
// its files, so there is nothing to save from the UI layer there.
export 'save_file_noop.dart'
    if (dart.library.ui_web) 'save_file_web.dart'
    show saveFile, saveBytesToDisk;

/// The platform's save-to-disk flow for a named byte payload.
///
/// Returns the saved path on success, [CanceledException] when the user
/// closed the save dialog without saving, and any other error when the
/// platform failed to write the file. Injectable so the transfer flow above
/// the dialog can be tested without a real dialog.
typedef SaveBytesToDisk = Future<Result<String>> Function({
  required String filename,
  required String mimeType,
  required Uint8List bytes,
});
