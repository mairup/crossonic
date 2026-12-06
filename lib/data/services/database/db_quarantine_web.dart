/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:js_interop';

// web ships as a transitive dependency of flutter_web_plugins; the browser
// storage APIs (OPFS and IndexedDB) are only reachable through it.
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

/// Removes the stored drift database from browser storage so the next open
/// builds a fresh database in its place.
///
/// The OPFS entry (`drift_db/<name>`, where drift's wasm worker keeps the
/// database) is removed recursively; the legacy IndexedDB database of the
/// same name is deleted as well. The File System Access API as bound by
/// `package:web` exposes no rename/move, so unlike the native quarantine
/// this cannot keep the old state aside — it is an app-driven reset, which
/// is the approved recovery policy (users are never asked to clear storage
/// by hand). Returns a human-readable detail for the recovery report.
Future<String?> quarantineDriftDatabase(String databaseName) async {
  final details = <String>[];

  try {
    final storage = web.window.navigator.storage;
    final root = await storage.getDirectory().toDart;
    final driftDirectory = await root
        .getDirectoryHandle('drift_db')
        .toDart;
    await driftDirectory
        .removeEntry(
          databaseName,
          web.FileSystemRemoveOptions(recursive: true),
        )
        .toDart;
    details.add('removed OPFS entry drift_db/$databaseName');
  } catch (e) {
    details.add('OPFS removal failed: $e');
  }

  try {
    // Fire-and-forget: the request completes on the browser's schedule; a
    // missing database is a no-op, and the fresh open below does not read
    // IndexedDB when OPFS is available.
    web.window.indexedDB.deleteDatabase(databaseName);
    details.add('deleted IndexedDB database $databaseName');
  } catch (e) {
    details.add('IndexedDB deletion failed: $e');
  }

  return details.join('; ');
}