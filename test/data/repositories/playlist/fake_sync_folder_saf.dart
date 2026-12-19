/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/utils/exceptions.dart';

/// An in-memory [SyncFolderSafClient] serving [bytesByPath] as a tree with
/// `content://` document URIs and a fixed modification time.
class FakeSyncFolderSafClient implements SyncFolderSafClient {
  static final fixedMtime = DateTime.utc(2024, 1, 1, 12);

  FakeSyncFolderSafClient(this.bytesByPath);

  final Map<String, List<int>> bytesByPath;
  final Map<String, String> docUriByPath = {};

  String _docUri(String path) =>
      'content://mock/document/${Uri.encodeComponent(path)}';

  @override
  Future<String?> pickDirectory({String? initialUri}) async => null;

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async {
    return bytesByPath.entries.map((entry) {
      final uri = docUriByPath.putIfAbsent(entry.key, () => _docUri(entry.key));
      return SafTreeEntry(
        relativePath: entry.key,
        documentUri: uri,
        lastModified: fixedMtime,
        size: entry.value.length,
      );
    }).toList();
  }

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async {
    final match = docUriByPath.entries
        .where((e) => e.value == sourceDocUri)
        .firstOrNull;
    if (match == null) {
      throw const AppException('Source SAF document missing');
    }
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytesByPath[match.key]!);
  }
}
