/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/local_library/sync_folder_target.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// A [SyncFolderSafClient] that is only ever stored on the target, never
/// called: the resolver must not touch the folder to decide what it is.
class SilentSafClient implements SyncFolderSafClient {
  @override
  Future<String?> pickDirectory({String? initialUri}) async =>
      throw UnimplementedError();

  @override
  Future<Result<void>> validateTreeUri(String treeUri) async =>
      throw UnimplementedError();

  @override
  Future<Map<String, String>> listChildren(String treeUri) async =>
      throw UnimplementedError();

  @override
  Future<List<SafTreeEntry>> listTree(String treeUri) async =>
      throw UnimplementedError();

  @override
  Future<bool> deleteDocument(String documentUri) async =>
      throw UnimplementedError();

  @override
  Future<String> copyFileToTree({
    required String sourcePath,
    required String treeUri,
    required String displayName,
    String? existingDocUri,
  }) async => throw UnimplementedError();

  @override
  Future<void> copyDocumentToFile({
    required String sourceDocUri,
    required String destPath,
  }) async => throw UnimplementedError();

  @override
  Future<String> copyDocumentToTree({
    required String sourceDocUri,
    required String destTreeUri,
    required String displayName,
    String? existingDocUri,
  }) async => throw UnimplementedError();

  @override
  Future<String> ensureDirectory({
    required String treeUri,
    required String relativePath,
  }) async => throw UnimplementedError();
}

void main() {
  test('no folder resolves to no target', () {
    expect(syncFolderTargetFor(null), isNull);
    expect(syncFolderTargetFor(''), isNull);
  });

  test('a plain path is a filesystem folder storing plain locations', () {
    final temp = Directory.systemTemp.createTempSync('sync-folder-target');
    addTearDown(() => temp.deleteSync(recursive: true));

    final target = syncFolderTargetFor(p.join(temp.path, 'music'));

    expect(target, isA<FileSystemSyncFolder>());
    expect(target!.storesContentUri, isFalse);
  });

  test('a content URI is a SAF folder storing content URIs', () {
    final target = syncFolderTargetFor(
      'content://tree/x',
      saf: SilentSafClient(),
    );

    expect(target, isA<SafSyncFolder>());
    expect(target!.storesContentUri, isTrue);
  });

  test('an iOS bookmark the app cannot open as a folder has no target', () {
    expect(syncFolderTargetFor('urlbookmark://x'), isNull);
  });
}
