/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Moves the stored drift database files aside so the next open builds a
/// fresh database in their place.
///
/// The main file and its WAL/SHM companions are renamed to
/// `<name>.sqlite.corrupt-<millis>` in the same directory: the old state
/// survives for forensics instead of being deleted. Returns a human-readable
/// detail with the FULL quarantine paths for the recovery report and the
/// log, or a note when no database files existed.
Future<String?> quarantineDriftDatabase(String databaseName) async {
  final directory = await getApplicationSupportDirectory();
  final base = p.join(directory.path, '$databaseName.sqlite');
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final moved = <String>[];
  for (final suffix in ['', '-wal', '-shm']) {
    final file = File('$base$suffix');
    if (!file.existsSync()) continue;
    final target = '$base$suffix.corrupt-$stamp';
    await file.rename(target);
    moved.add(target);
  }
  if (moved.isEmpty) {
    return 'no database files found in ${directory.path}';
  }
  return 'moved aside: ${moved.join(', ')}';
}