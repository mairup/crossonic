/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/local_library/folder_source_platform.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// A [SyncFolderSafClient] recording the pick requests it is handed. The rest
/// of the surface is never reached by the picker, so it throws.
class RecordingSafClient implements SyncFolderSafClient {
  final List<String?> picks = [];
  String? result;

  @override
  Future<String?> pickDirectory({String? initialUri}) async {
    picks.add(initialUri);
    return result;
  }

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
  group('defaultFolderPicker', () {
    test('Android picks through the SAF client, never the desktop picker', () async {
      final saf = RecordingSafClient()
        ..result =
            'content://com.android.externalstorage.documents/tree/primary%3AMusic';
      var desktopCalls = 0;
      final picker = defaultFolderPicker(
        platform: TargetPlatform.android,
        saf: saf,
        desktopPicker: ({String? initialFolder}) async {
          desktopCalls++;
          return null;
        },
      );

      final picked = await picker(initialFolder: 'content://tree/old');

      expect(picked, saf.result);
      expect(saf.picks, ['content://tree/old']);
      expect(desktopCalls, 0);
    });

    for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
      test(
        '$platform picks through the injected desktop picker, never SAF',
        () async {
          final saf = RecordingSafClient();
          final seen = <String?>[];
          final picker = defaultFolderPicker(
            platform: platform,
            saf: saf,
            desktopPicker: ({String? initialFolder}) async {
              seen.add(initialFolder);
              return '/home/mai/Music';
            },
          );

          final picked = await picker(initialFolder: '/home/mai/Music');

          expect(picked, '/home/mai/Music');
          expect(seen, ['/home/mai/Music']);
          expect(saf.picks, isEmpty);
        },
      );
    }

    // The web branch is the `kIsWeb` guard at the top of defaultFolderPicker.
    // kIsWeb cannot be faked in a VM test (it is a compile-time constant), so a
    // VM run always takes the platform dispatch above; the guard itself is
    // covered by reading the source and by the web build that exercises it.
  });

  group('isPlainFolderPath', () {
    test('an absolute path is a plain path', () {
      expect(isPlainFolderPath('/home/mai/Music'), isTrue);
    });

    test('a ~ path stays a plain path string; expanding it is not our job', () {
      expect(isPlainFolderPath('~/Music'), isTrue);
    });

    test('a SAF tree URI is not a path', () {
      expect(
        isPlainFolderPath(
          'content://com.android.externalstorage.documents/tree/primary%3AMusic',
        ),
        isFalse,
      );
    });

    test('a bookmark URI is not a path', () {
      expect(isPlainFolderPath('urlbookmark://abc123'), isFalse);
    });

    test('null and blank are not paths', () {
      expect(isPlainFolderPath(null), isFalse);
      expect(isPlainFolderPath(''), isFalse);
      expect(isPlainFolderPath('   '), isFalse);
    });
  });
}
