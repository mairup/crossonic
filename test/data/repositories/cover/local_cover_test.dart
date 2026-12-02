/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as path;

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

/// A tiny JPEG header: enough bytes for the cache bookkeeping, no decoder is
/// involved in these tests.
final Uint8List localCoverBytes = Uint8List.fromList(
  const [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 5, 6, 7, 8],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late Directory cacheDir;
  late MockAuthRepository auth;
  late MockSubsonicRepository subsonic;

  setUp(() async {
    db = Database(NativeDatabase.memory());
    cacheDir = await Directory.systemTemp.createTemp('local-covers');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel("plugins.flutter.io/path_provider"),
          (_) async => cacheDir.path,
        );
    auth = MockAuthRepository();
    subsonic = MockSubsonicRepository();
    // there is no server in the local-first state: any real cover request is
    // a bug, so make it fail loudly
    when(
      () => subsonic.getCoverUri(
        any(),
        size: any(named: 'size'),
        constantSalt: any(named: 'constantSalt'),
      ),
    ).thenThrow(UnsupportedError('no server to fetch covers from'));
  });

  tearDown(() async {
    await db.close();
    // emptyCache() removes the cache directory itself, so it may be gone
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  });

  /// A real cover repository wired to a local library that owns [covers].
  CoverRepository startRepository({
    required bool hasServer,
    Map<String, Uint8List> covers = const {},
  }) {
    when(() => auth.isAuthenticated).thenReturn(false);
    when(() => auth.hasServer).thenReturn(hasServer);
    final repo = CoverRepository(
      authRepository: auth,
      subsonicRepository: subsonic,
      database: db,
      localProvider: (coverId, size) async => covers[coverId],
    );
    repo.overrideCacheDir(cacheDir.path);
    return repo;
  }

  /// Writes a cover row and its file, as the scanner does. The row goes first:
  /// the repository's startup sweep deletes cache files without a row, and it
  /// runs concurrently with the test, so a file written first can be swept.
  Future<void> seedCover(String coverId, int size, List<int> bytes) async {
    final now = DateTime.now();
    await db
        .into(db.coverCacheTable)
        .insert(
          CoverCacheTableCompanion.insert(
            coverId: coverId,
            size: size,
            fileFullyWritten: true,
            downloadTime: now,
            validTill: now.add(const Duration(days: 3650)),
            fileSizeKB: bytes.length ~/ 1000,
          ),
        );
    final file = File(
      path.join(
        cacheDir.path,
        "${CoverRepository.base64UrlCodec.encode(coverId)}-$size",
      ),
    );
    await file.create(recursive: true);
    await file.writeAsBytes(bytes);
  }

  test(
    'a local cover is served from the library bytes, no network request',
    () async {
      final repo = startRepository(
        hasServer: false,
        covers: {'local:cover1': localCoverBytes},
      );

      final file = await repo.loadCoverFile('local:cover1', 256);

      expect(await file.readAsBytes(), localCoverBytes);
      // the served bytes are cached, so a repeat read needs no provider
      expect(await repo.readCoverBytes('local:cover1', 256), localCoverBytes);
    },
  );

  test(
    'a local cover missing at the exact size falls back to the stored copy',
    () async {
      final repo = startRepository(hasServer: false, covers: const {});
      // the scanner stored the embedded cover at the scan size
      await seedCover('local:cover2', 1024, localCoverBytes);

      final bytes = await repo.readCoverBytes('local:cover2', 1024);

      expect(bytes, localCoverBytes);
    },
  );

  test(
    'starting with no real server keeps the local cover cache',
    () async {
      await seedCover('local:cover3', 1024, localCoverBytes);

      final repo = startRepository(hasServer: false);
      await pumpEventQueue();

      expect(await db.managers.coverCacheTable.count(), 1);
      expect(await repo.readCoverBytes('local:cover3', 1024), localCoverBytes);
    },
  );

  test(
    'logging out of a real server still empties the cover cache',
    () async {
      await seedCover('local:cover4', 1024, localCoverBytes);

      final repo = startRepository(hasServer: true);
      await pumpEventQueue();

      expect(await db.managers.coverCacheTable.count(), 0);
      expect(await repo.readCoverBytes('local:cover4', 1024), isNull);
    },
  );
}
