/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/utils/exceptions.dart';
import 'package:flutter/services.dart';

/// Whether [value] is an Android Storage Access Framework tree URI.
bool isSafTreeUri(String value) => value.trim().startsWith('content://');

/// Whether [value] is an iOS security-scoped bookmark URI.
bool isBookmarkUri(String value) => value.trim().startsWith('urlbookmark://');

/// A file discovered while walking an SAF tree.
class SafTreeEntry {
  final String relativePath;
  final String documentUri;
  final DateTime lastModified;
  final int size;

  const SafTreeEntry({
    required this.relativePath,
    required this.documentUri,
    required this.lastModified,
    required this.size,
  });
}

/// Human-readable label for a local folder path or SAF tree URI.
String formatSyncFolderDisplay(String folder) {
  if (!isSafTreeUri(folder)) return folder;
  final uri = Uri.tryParse(folder);
  if (uri == null || uri.pathSegments.isEmpty) return folder;
  final segments = uri.pathSegments;
  final treeIndex = segments.indexOf('tree');
  final treeDocId = (treeIndex >= 0 && treeIndex + 1 < segments.length)
      ? segments[treeIndex + 1]
      : segments.last;
  if (treeDocId.isEmpty) return folder;
  final colon = treeDocId.indexOf(':');
  if (colon < 0) return treeDocId;
  final volume = treeDocId.substring(0, colon);
  final relPath = treeDocId
      .substring(colon + 1)
      .replaceAll(RegExp(r'^/+|/+$'), '');
  final base = switch (volume.toLowerCase()) {
    'primary' => 'Internal storage',
    'home' => 'Documents',
    _ => volume,
  };
  return relPath.isEmpty ? base : '$base/$relPath';
}

/// Read-only bridge for an Android Storage Access Framework (SAF) folder:
/// the personal local library is only ever picked, listed and read.
abstract interface class SyncFolderSafClient {
  Future<String?> pickDirectory({String? initialUri});

  Future<List<SafTreeEntry>> listTree(String treeUri);

  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  });
}

class MethodChannelSyncFolderSaf implements SyncFolderSafClient {
  static const _channel = MethodChannel('org.crossonic.app.sync_folder');

  @override
  Future<String?> pickDirectory({String? initialUri}) async {
    try {
      return await _channel.invokeMethod<String>('pickDirectory', {
        'initialUri': initialUri,
      });
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Cannot open folder picker');
    }
  }

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async {
    try {
      final result = await _channel.invokeMethod<List>('listTree', {
        'treeUri': treeUri,
      });
      if (result == null) return const [];
      return result.map((raw) {
        final map = Map<String, Object?>.from(raw as Map);
        return SafTreeEntry(
          relativePath: map['path'] as String,
          documentUri: map['uri'] as String,
          lastModified: DateTime.fromMillisecondsSinceEpoch(
            (map['mtime'] as num).toInt(),
            isUtc: true,
          ),
          size: (map['size'] as num).toInt(),
        );
      }).toList();
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to list folder contents');
    }
  }

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async {
    try {
      await _channel.invokeMethod<bool>('copyDocumentToFile', {
        'sourceDocUri': sourceDocUri,
        'destPath': destPath,
      });
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to copy file');
    }
  }
}
