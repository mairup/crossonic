/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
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

/// Human-readable folder label for the Local Synchronization settings page.
String formatSyncFolderDisplay(String? folder, {required bool isDefault}) {
  if (isDefault || folder == null || folder.isEmpty) {
    return "Default";
  }
  if (isSafTreeUri(folder)) {
    final uri = Uri.tryParse(folder);
    if (uri == null || uri.pathSegments.isEmpty) {
      return folder;
    }
    final segments = uri.pathSegments;
    final treeIndex = segments.indexOf('tree');
    final treeDocId = (treeIndex >= 0 && treeIndex + 1 < segments.length)
        ? segments[treeIndex + 1]
        : segments.last;
    if (treeDocId.isEmpty) {
      return folder;
    }
    final colon = treeDocId.indexOf(':');
    if (colon < 0) {
      return treeDocId;
    }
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
  return folder;
}

/// Bridge for Android Storage Access Framework (SAF) folder operations.
abstract interface class SyncFolderSafClient {
  Future<String?> pickDirectory({String? initialUri});

  Future<Result<void>> validateTreeUri(String treeUri);

  Future<Map<String, String>> listChildren(String treeUri);

  Future<List<SafTreeEntry>> listTree(String treeUri);

  Future<bool> deleteDocument(String documentUri);

  Future<String> copyFileToTree({
    required String sourcePath,
    required String treeUri,
    required String displayName,
    String? existingDocUri,
  });

  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  });

  Future<String> copyDocumentToTree({
    required String sourceDocUri,
    required String destTreeUri,
    required String displayName,
    String? existingDocUri,
  });

  /// Creates the directory chain [relativePath] under [treeUri] (segments
  /// separated by `/`) and returns the tree-scoped document URI of the deepest
  /// directory, for writing a file into it. Existing directories are reused.
  Future<String> ensureDirectory({
    required String treeUri,
    required String relativePath,
  });
}

/// Optional targeted document lookup for [SyncFolderSafClient] implementations
/// that walk only the path segments of `relativePath` without scanning the
/// entire tree.
abstract interface class SyncFolderSafDocumentLookup {
  Future<SafTreeEntry?> findDocument({
    required String treeUri,
    required String relativePath,
  });
}

extension SyncFolderSafClientLookup on SyncFolderSafClient {
  /// Resolves the single file at [relativePath] under [treeUri], walking only
  /// its path segments when the client supports [SyncFolderSafDocumentLookup].
  Future<SafTreeEntry?> findDocument({
    required String treeUri,
    required String relativePath,
  }) async {
    final self = this;
    if (self is SyncFolderSafDocumentLookup) {
      // the cast is load-bearing: `is` does not promote to an unrelated
      // interface type, so `self.findDocument` would resolve back to this
      // extension and recurse until the stack overflows
      return (self as SyncFolderSafDocumentLookup).findDocument(
        treeUri: treeUri,
        relativePath: relativePath,
      );
    }
    final entries = await listTree(treeUri);
    for (final entry in entries) {
      if (entry.relativePath == relativePath) return entry;
    }
    return null;
  }
}

class MethodChannelSyncFolderSaf
    implements SyncFolderSafClient, SyncFolderSafDocumentLookup {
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
  Future<Result<void>> validateTreeUri(String treeUri) async {
    try {
      await _channel.invokeMethod<bool>('validateTreeUri', {
        'treeUri': treeUri,
      });
      return const Result.ok(null);
    } on PlatformException catch (e) {
      return Result.error(AppException(e.message ?? 'Cannot access folder'));
    }
  }

  @override
  Future<Map<String, String>> listChildren(String treeUri) async {
    try {
      final result = await _channel.invokeMapMethod<String, String>(
        'listChildren',
        {'treeUri': treeUri},
      );
      return result ?? const {};
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to list folder contents');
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
        return _entryFromMap(map);
      }).toList();
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to list folder contents');
    }
  }

  @override
  Future<SafTreeEntry?> findDocument({
    required String treeUri,
    required String relativePath,
  }) async {
    try {
      final result = await _channel.invokeMethod<Map>('findDocument', {
        'treeUri': treeUri,
        'relativePath': relativePath,
      });
      if (result == null) return null;
      return _entryFromMap(Map<String, Object?>.from(result));
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to find document');
    }
  }

  static SafTreeEntry _entryFromMap(Map<String, Object?> map) => SafTreeEntry(
    relativePath: map['path'] as String,
    documentUri: map['uri'] as String,
    lastModified: DateTime.fromMillisecondsSinceEpoch(
      (map['mtime'] as num).toInt(),
      isUtc: true,
    ),
    size: (map['size'] as num).toInt(),
  );

  @override
  Future<bool> deleteDocument(String documentUri) async {
    try {
      final deleted = await _channel.invokeMethod<bool>('deleteDocument', {
        'documentUri': documentUri,
      });
      return deleted ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<String> copyFileToTree({
    required String sourcePath,
    required String treeUri,
    required String displayName,
    String? existingDocUri,
  }) async {
    try {
      final uri = await _channel.invokeMethod<String>('copyFileToTree', {
        'sourcePath': sourcePath,
        'treeUri': treeUri,
        'displayName': displayName,
        'existingDocUri': existingDocUri,
      });
      if (uri == null || uri.isEmpty) {
        throw const AppException('Failed to copy file to folder');
      }
      return uri;
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to copy file');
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

  @override
  Future<String> copyDocumentToTree({
    required String sourceDocUri,
    required String destTreeUri,
    required String displayName,
    String? existingDocUri,
  }) async {
    try {
      final uri = await _channel.invokeMethod<String>('copyDocumentToTree', {
        'sourceDocUri': sourceDocUri,
        'destTreeUri': destTreeUri,
        'displayName': displayName,
        'existingDocUri': existingDocUri,
      });
      if (uri == null || uri.isEmpty) {
        throw const AppException('Failed to copy file to folder');
      }
      return uri;
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to copy file');
    }
  }

  @override
  Future<String> ensureDirectory({
    required String treeUri,
    required String relativePath,
  }) async {
    try {
      final uri = await _channel.invokeMethod<String>('ensureDirectory', {
        'treeUri': treeUri,
        'relativePath': relativePath,
      });
      if (uri == null || uri.isEmpty) {
        throw const AppException('Failed to create folder');
      }
      return uri;
    } on PlatformException catch (e) {
      throw AppException(e.message ?? 'Failed to create folder');
    }
  }
}
