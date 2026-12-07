/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:file/memory.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as path;

class MockAuthRepository extends Mock implements AuthRepository {
  final List<VoidCallback> _listeners = [];

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void fireAuthChanged() {
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }
}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

/// A tiny JPEG header: enough bytes for the cache bookkeeping, no decoder is
/// involved in these tests.
final Uint8List localCoverBytes = Uint8List.fromList(const [
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  1,
  2,
  3,
  4,
  5,
  6,
  7,
  8,
]);

/// A real decodable 8x8 PNG for testing downscaling of local covers.
final Uint8List realPngBytes = Uint8List.fromList(
  img.encodePng(img.Image(width: 8, height: 8)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late Directory cacheDir;
  late MockAuthRepository auth;
  late MockSubsonicRepository subsonic;

  final localServer = ServerConfig(
    id: AuthRepository.localServerId,
    label: 'Local library',
    uri: AuthRepository.localServerUri,
    isLocal: true,
  );
  final serverA = ServerConfig(
    id: 'srv-a',
    label: 'Server A',
    uri: Uri.parse('https://a.example.com'),
  );
  final serverB = ServerConfig(
    id: 'srv-b',
    label: 'Server B',
    uri: Uri.parse('https://b.example.com'),
  );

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

  void stubAuth({
    required List<ServerConfig> servers,
    Set<String> authenticated = const {},
    bool isAuthenticated = false,
  }) {
    when(() => auth.servers).thenReturn(servers);
    when(() => auth.hasServer).thenReturn(servers.any((s) => !s.isLocal));
    when(() => auth.isAuthenticated).thenReturn(isAuthenticated);
    when(() => auth.isServerAuthenticated(any())).thenAnswer((inv) {
      final id = inv.positionalArguments.first as String;
      if (id == AuthRepository.localServerId) return true;
      return authenticated.contains(id);
    });
  }

  /// A real cover repository wired to a local library that owns [covers].
  CoverRepository startRepository({
    bool hasServer = false,
    Map<String, Uint8List> covers = const {},
    bool web = false,
  }) {
    stubAuth(
      servers: hasServer ? [localServer, serverA] : [localServer],
      authenticated: const {},
      isAuthenticated: false,
    );
    final repo = CoverRepository(
      authRepository: auth,
      subsonicRepository: subsonic,
      database: db,
      persistBytesInRow: web,
      fs: web ? MemoryFileSystem() : null,
      localProvider: (coverId, size) async => covers[coverId],
    );
    if (!web) {
      repo.overrideCacheDir(cacheDir.path);
    }
    return repo;
  }

  /// Writes a cover row and its file, as the scanner does. The row goes first:
  /// the repository's startup sweep deletes cache files without a row, and it
  /// runs concurrently with the test, so a file written first can be swept.
  Future<void> seedCover(
    String coverId,
    int size,
    List<int> bytes, {
    bool persistBytesInRow = false,
  }) async {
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
            bytes: persistBytesInRow
                ? Value(Uint8List.fromList(bytes))
                : const Value.absent(),
          ),
        );
    if (!persistBytesInRow) {
      final file = File(
        path.join(
          cacheDir.path,
          "${CoverRepository.base64UrlCodec.encode(coverId)}-$size",
        ),
      );
      await file.create(recursive: true);
      await file.writeAsBytes(bytes);
    }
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
    'readCoverBytes resolves unscoped scanner covers and size fallbacks',
    () async {
      final repo = startRepository(hasServer: false);
      // scanner stores embedded art under unscoped uuid at 1024
      await seedCover('uuid-1', 1024, localCoverBytes);
      // scanner stores folder art under unscoped folder-<hash> at 1024
      await seedCover('folder-abc', 1024, realPngBytes);

      // exact size lookup via local-scoped id
      expect(await repo.readCoverBytes('local:uuid-1', 1024), localCoverBytes);
      // smaller requested size falls back to stored 1024 copy
      expect(await repo.readCoverBytes('local:uuid-1', 256), localCoverBytes);
      expect(await repo.readCoverBytes('local:folder-abc', 128), realPngBytes);
    },
  );

  test('readCoverBytes prefers smallest cached size >= requested, then largest smaller', () async {
    final repo = startRepository(hasServer: false);
    final bytes128 = Uint8List.fromList([1, 2, 8]);
    final bytes512 = Uint8List.fromList([5, 1, 2]);
    final bytes1024 = Uint8List.fromList([1, 0, 2, 4]);
    await seedCover('multi', 128, bytes128);
    await seedCover('multi', 512, bytes512);
    await seedCover('multi', 1024, bytes1024);

    expect(await repo.readCoverBytes('local:multi', 256), bytes512);

    // when only a smaller size exists, return the largest available
    await seedCover('only-small', 128, bytes128);
    expect(await repo.readCoverBytes('local:only-small', 512), bytes128);
  });

  test('loadCoverFile downscales unscoped scanner embedded & folder art without HTTP', () async {
    final repo = startRepository(hasServer: false);
    await seedCover('embed-uuid', 1024, realPngBytes);
    await seedCover('folder-deadbeef', 1024, realPngBytes);

    final embedFile = await repo.loadCoverFile('local:embed-uuid', 4);
    final embedDecoded = img.decodeImage(await embedFile.readAsBytes());
    expect(embedDecoded, isNotNull);
    expect(embedDecoded!.width, 4);
    expect(embedDecoded.height, 4);

    final folderFile = await repo.loadCoverFile('local:folder-deadbeef', 4);
    final folderDecoded = img.decodeImage(await folderFile.readAsBytes());
    expect(folderDecoded, isNotNull);
    expect(folderDecoded!.width, 4);
    expect(folderDecoded.height, 4);

    verifyNever(
      () => subsonic.getCoverUri(
        any(),
        size: any(named: 'size'),
        constantSalt: any(named: 'constantSalt'),
      ),
    );
  });

  test('missing local cover throws cleanly without attempting HTTP', () async {
    final repo = startRepository(hasServer: false);

    await expectLater(
      repo.loadCoverFile('local:does-not-exist', 256),
      throwsA(isA<StateError>()),
    );
    verifyNever(
      () => subsonic.getCoverUri(
        any(),
        size: any(named: 'size'),
        constantSalt: any(named: 'constantSalt'),
      ),
    );
  });

  test(
    'an unscoped local cover id is served without an HTTP round-trip',
    () async {
      // playlist covers and song rows carry the raw id: the local branch must
      // answer them instead of asking a server that cannot know the id
      final repo = startRepository(
        hasServer: true,
        covers: {'playlist-1': localCoverBytes},
      );

      final file = await repo.loadCoverFile('playlist-1', 256);

      expect(await file.readAsBytes(), localCoverBytes);
      verifyNever(
        () => subsonic.getCoverUri(
          any(),
          size: any(named: 'size'),
          constantSalt: any(named: 'constantSalt'),
        ),
      );
    },
  );

  test(
    'an unscoped id the local library does not own still goes to the server',
    () async {
      final repo = startRepository(hasServer: true);

      // no localProvider bytes, no cache row and no local_songs row for this
      // id: a legacy raw remote id, which the server path answers for (the
      // mock throws loudly when reached)
      await expectLater(
        repo.loadCoverFile('remote-raw-id', 256),
        throwsA(isA<UnsupportedError>()),
      );
      verify(
        () => subsonic.getCoverUri(
          'remote-raw-id',
          size: any(named: 'size'),
          constantSalt: any(named: 'constantSalt'),
        ),
      ).called(1);
    },
  );

  test('starting with no real server keeps the local cover cache', () async {
    await seedCover('local:cover3', 1024, localCoverBytes);

    final repo = startRepository(hasServer: false);
    await pumpEventQueue();

    expect(await db.managers.coverCacheTable.count(), 1);
    expect(await repo.readCoverBytes('local:cover3', 1024), localCoverBytes);
  });

  test(
    'adding an unauthenticated server or switching to local keeps all covers',
    () async {
      await seedCover('uuid-local', 1024, localCoverBytes);
      await seedCover('folder-local', 1024, localCoverBytes);
      await seedCover('local:playlist1', 1024, localCoverBytes);
      await seedCover('srv-a:album1', 512, localCoverBytes);

      stubAuth(
        servers: [localServer, serverA],
        authenticated: {'srv-a'},
        isAuthenticated: true,
      );
      final repo = CoverRepository(
        authRepository: auth,
        subsonicRepository: subsonic,
        database: db,
      );
      repo.overrideCacheDir(cacheDir.path);
      await pumpEventQueue();

      // Add serverB (not logged in yet -> active is unauthenticated -> isAuthenticated=false)
      stubAuth(
        servers: [localServer, serverA, serverB],
        authenticated: {'srv-a'},
        isAuthenticated: false,
      );
      auth.fireAuthChanged();
      await pumpEventQueue();

      // Switch active server to local -> isAuthenticated=false
      stubAuth(
        servers: [localServer, serverA, serverB],
        authenticated: {'srv-a'},
        isAuthenticated: false,
      );
      auth.fireAuthChanged();
      await pumpEventQueue();

      expect(await db.managers.coverCacheTable.count(), 4);
      expect(
        await repo.readCoverBytes('local:uuid-local', 1024),
        localCoverBytes,
      );
      expect(
        await repo.readCoverBytes('local:folder-local', 1024),
        localCoverBytes,
      );
      expect(
        await repo.readCoverBytes('local:playlist1', 1024),
        localCoverBytes,
      );
      expect(await repo.readCoverBytes('srv-a:album1', 512), localCoverBytes);
    },
  );

  test('logging out of a real server wipes only that server and keeps local & other server covers', () async {
    await seedCover('uuid-local', 1024, localCoverBytes);
    await seedCover('folder-local', 1024, localCoverBytes);
    await seedCover('local:cover4', 1024, localCoverBytes);
    await seedCover('srv-a:album1', 512, localCoverBytes);
    await seedCover('srv-b:album2', 512, localCoverBytes);

    stubAuth(
      servers: [localServer, serverA, serverB],
      authenticated: {'srv-a', 'srv-b'},
      isAuthenticated: true,
    );
    final repo = CoverRepository(
      authRepository: auth,
      subsonicRepository: subsonic,
      database: db,
    );
    repo.overrideCacheDir(cacheDir.path);
    await pumpEventQueue();

    // Log out of serverA only; serverB stays authenticated
    stubAuth(
      servers: [localServer, serverA, serverB],
      authenticated: {'srv-b'},
      isAuthenticated: false,
    );
    auth.fireAuthChanged();
    await pumpEventQueue();

    expect(await repo.readCoverBytes('srv-a:album1', 512), isNull);
    expect(await (await repo.cacheFile('srv-a:album1', 512)).exists(), isFalse);
    // serverB and all local covers remain intact
    expect(await repo.readCoverBytes('srv-b:album2', 512), localCoverBytes);
    expect(
      await repo.readCoverBytes('local:uuid-local', 1024),
      localCoverBytes,
    );
    expect(
      await repo.readCoverBytes('local:folder-local', 1024),
      localCoverBytes,
    );
    expect(await repo.readCoverBytes('local:cover4', 1024), localCoverBytes);
    expect(await db.managers.coverCacheTable.count(), 4);
  });

  test(
    'replacing the bytes of a cover bumps its generation so widgets re-resolve',
    () async {
      final repo = startRepository(hasServer: false);
      // a cover nobody stored yet is generation 0
      expect(repo.coverGeneration('folder-abc'), 0);

      await repo.putCover('folder-abc', localCoverBytes);
      expect(repo.coverGeneration('folder-abc'), 1);
      // the scoped-local mirror of an unscoped id bumps with it, so a widget
      // that ever resolved the scoped form re-resolves too
      expect(repo.coverGeneration('local:folder-abc'), 1);

      // the artwork on disk was replaced: same id, new bytes
      final v2 = Uint8List.fromList(List<int>.filled(12, 9)..[0] = 42);
      await repo.putCover('folder-abc', v2);
      expect(repo.coverGeneration('folder-abc'), 2);
      expect(repo.coverGeneration('local:folder-abc'), 2);

      // and the store really serves the new bytes under the same id
      expect(await repo.readCoverBytes('folder-abc', 1024), v2);
    },
  );

  test('web mode downscales local cover from DB row after reload without path_provider', () async {
    // Remove path_provider mock to prove web mode never calls it!
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel("plugins.flutter.io/path_provider"),
          null,
        );
    await seedCover(
      'web-local-uuid',
      1024,
      realPngBytes,
      persistBytesInRow: true,
    );

    final repo = startRepository(web: true);
    final resizedBytes = await repo.loadCoverBytes('local:web-local-uuid', 4);
    expect(resizedBytes, isNotNull);
    final decoded = img.decodeImage(resizedBytes!);
    expect(decoded, isNotNull);
    expect(decoded!.width, 4);
    expect(decoded.height, 4);

    // Resized copy is persisted in the DB row too
    final row = await db.managers.coverCacheTable
        .filter((f) => f.coverId('local:web-local-uuid') & f.size(4))
        .getSingleOrNull();
    expect(row?.bytes, isNotNull);
  });
}
