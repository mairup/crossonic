/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/cover/cover_connectivity.dart';
import 'package:crossonic/data/repositories/cover/cover_image_provider.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:file/memory.dart';
import 'package:file/local.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    hide FileSystem;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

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

/// Drives [CoverRetryBus] by hand: the test flips the network state and the bus
/// fires, exactly as the connectivity plugin would on a device.
class FakeConnectivity implements ConnectivitySource {
  final StreamController<List<ConnectivityResult>> _controller =
      StreamController.broadcast();

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _controller.stream;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => const [
    ConnectivityResult.none,
  ];

  void emit(List<ConnectivityResult> result) => _controller.add(result);
}

/// A cover repository with a fake server: the "download" writes the bytes it
/// holds into the cache file and the row, the way the real web helper does, and
/// counts every request, so a test can prove that a miss ends in a fetch.
class TestRepo extends CoverRepository {
  final Database db;
  final Map<String, Uint8List> server = {};
  int downloads = 0;

  TestRepo({
    required super.authRepository,
    required super.subsonicRepository,
    required super.database,
    required super.connectivity,
    required super.fs,
    required super.persistBytesInRow,
  }) : db = database;

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) async {
    downloads++;
    final bytes = server[url];
    if (bytes == null) throw Exception('offline: nothing to fetch for $url');
    final parts = url.split('\t');
    final size = int.parse(parts[1]);
    final file = await cacheFile(parts[0], size);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    final now = DateTime.now();
    await db
        .into(db.coverCacheTable)
        .insertOnConflictUpdate(
          CoverCacheTableCompanion.insert(
            coverId: parts[0],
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
    return FileInfo(
      file,
      FileSource.Online,
      DateTime.now().add(const Duration(days: 3650)),
      url,
    );
  }
}

/// A decodable 1x1 PNG, used as cover bytes.
final Uint8List pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late Directory cacheDir;
  late MockAuthRepository auth;
  late MockSubsonicRepository subsonic;
  late FakeConnectivity connectivity;

  late void Function(FlutterErrorDetails)? previousFlutterError;
  final flutterErrors = <FlutterErrorDetails>[];

  setUp(() async {
    db = Database(NativeDatabase.memory());
    cacheDir = await Directory.systemTemp.createTemp('cover-recovery');
    auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(true);
    when(() => auth.hasServer).thenReturn(true);
    subsonic = MockSubsonicRepository();
    connectivity = FakeConnectivity();
    // the completer reports a failed load to FlutterError; the default handler
    // filters the stack, and the async gaps of a test stack trip its assertion
    previousFlutterError = FlutterError.onError;
    flutterErrors.clear();
    FlutterError.onError = (details) => flutterErrors.add(details);
  });

  tearDown(() async {
    FlutterError.onError = previousFlutterError;
    await db.close();
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  });

  // a cover load runs real IO (drift + the cache file): the event loop must
  // run before the assertions, and before tearDown closes the database
  Future<void> settle() => Future.delayed(const Duration(milliseconds: 100));

  TestRepo startRepo({required bool web, bool overrideDir = true}) {
    final repo = TestRepo(
      authRepository: auth,
      subsonicRepository: subsonic,
      database: db,
      connectivity: connectivity,
      // native mode decodes from the file, so it needs a real directory;
      // web mode keeps bytes in the row and uses the in-memory cache
      fs: web ? MemoryFileSystem() : const LocalFileSystem(),
      persistBytesInRow: web,
    );
    if (overrideDir) {
      repo.overrideCacheDir(web ? '/covers' : cacheDir.path);
    }
    return repo;
  }

  test('a memCache entry whose file the OS deleted re-fetches', () async {
    final repo = startRepo(web: false);
    final key = CoverRepository.getKey('cover', 256);
    repo.server[key] = pngBytes;

    final first = await repo.loadCoverFile('cover', 256);
    expect(await first.readAsBytes(), pngBytes);
    expect(repo.downloads, 1);

    // the OS removed the cache file, the row is still there
    await first.delete();

    final second = await repo.loadCoverFile('cover', 256);
    expect(repo.downloads, 2, reason: 'a dead cache entry must end in a fetch');
    expect(await second.readAsBytes(), pngBytes);
  });

  test('a 0-byte corrupt cache file is rejected and re-fetched', () async {
    final repo = startRepo(web: false);
    await settle();
    final key = CoverRepository.getKey('corrupt', 256);
    repo.server[key] = pngBytes;

    final first = await repo.loadCoverFile('corrupt', 256);
    expect(repo.downloads, 1);

    // Truncate the cached file to 0 bytes (corrupt write)
    await first.writeAsBytes(const []);

    final second = await repo.loadCoverFile('corrupt', 256);
    expect(repo.downloads, 2, reason: 'a 0-byte file must be re-fetched');
    expect(await second.readAsBytes(), pngBytes);
  });

  test(
    'a surviving row with a deleted file re-fetches at the next app start',
    () async {
      final repo = startRepo(web: false);
      final key = CoverRepository.getKey('cover', 256);
      repo.server[key] = pngBytes;
      await repo.loadCoverFile('cover', 256);
      expect(repo.downloads, 1);

      await (await repo.cacheFile('cover', 256)).delete();

      // a fresh instance: no memCache, only the row
      final restarted = startRepo(web: false);
      restarted.server[key] = pngBytes;
      final file = await restarted.loadCoverFile('cover', 256);

      expect(
        restarted.downloads,
        1,
        reason: 'row/file reconciliation must fetch',
      );
      expect(await file.readAsBytes(), pngBytes);
    },
  );

  test('web serves cover bytes from the row after a reload, with no server request', () async {
    final repo = startRepo(web: true);
    final key = CoverRepository.getKey('cover', 512);
    repo.server[key] = pngBytes;

    expect(await repo.loadCoverBytes('cover', 512), pngBytes);
    expect(repo.downloads, 1);

    // a page reload: the in-memory cache is empty, the IndexedDB row survives
    final reloaded = startRepo(web: true);
    expect(await reloaded.loadCoverBytes('cover', 512), pngBytes);
    expect(
      reloaded.downloads,
      0,
      reason: 'the cached row must serve the reload',
    );
    expect(await db.managers.coverCacheTable.count(), 1);
  });

  test(
    'web mode works without overrideCacheDir and never calls path_provider',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel("plugins.flutter.io/path_provider"),
            null,
          );
      final repo = startRepo(web: true, overrideDir: false);
      final key = CoverRepository.getKey('web-no-plugin', 512);
      repo.server[key] = pngBytes;

      expect(await repo.loadCoverBytes('web-no-plugin', 512), pngBytes);
      final file = await repo.cacheFile('web-no-plugin', 512);
      expect(file.path, startsWith('/covers/'));
      expect(await file.exists(), isTrue);
    },
  );

  test(
    'web mode logout clears server covers while preserving local covers',
    () async {
      final serverA = ServerConfig(
        id: 'srv-web',
        label: 'Web server',
        uri: Uri.parse('https://web.example.com'),
      );
      when(() => auth.servers).thenReturn([serverA]);
      when(() => auth.isServerAuthenticated('srv-web')).thenReturn(true);

      final repo = startRepo(web: true, overrideDir: false);
      await repo.putCover('srv-web:c1', pngBytes, size: 512);
      await repo.putCover('local:c2', pngBytes, size: 512);
      expect(await db.managers.coverCacheTable.count(), 2);

      when(() => auth.isServerAuthenticated('srv-web')).thenReturn(false);
      when(() => auth.isAuthenticated).thenReturn(false);
      auth.fireAuthChanged();
      await settle();

      expect(await repo.readCoverBytes('srv-web:c1', 512), isNull);
      expect(await repo.readCoverBytes('local:c2', 512), pngBytes);
      expect(await db.managers.coverCacheTable.count(), 1);
    },
  );

  test('emptyCache clears the rows that are the web cache', () async {
    final repo = startRepo(web: true);
    final key = CoverRepository.getKey('cover', 512);
    repo.server[key] = pngBytes;
    await repo.loadCoverBytes('cover', 512);
    expect(await db.managers.coverCacheTable.count(), 1);

    await repo.emptyCache();

    expect(await db.managers.coverCacheTable.count(), 0);
  });

  test(
    'a cover that failed offline is fetched when connectivity returns',
    () async {
      final repo = startRepo(web: false);
      final key = CoverRepository.getKey('cover', 256);

      final provider = CoverImageProvider(
        repo,
        coverId: 'cover',
        resolution: 256,
      );
      final image = Completer<ImageInfo>();
      provider
          .resolve(ImageConfiguration.empty)
          .addListener(
            // the first failure is the state under test; only the frame matters here
            ImageStreamListener((i, _) => image.complete(i)),
          );
      // a load runs real IO (drift, the cache file), which needs the event loop
      await settle();
      expect(repo.downloads, 1, reason: 'the offline attempt ran and failed');

      connectivity.emit([ConnectivityResult.wifi]);
      await settle();
      expect(
        repo.downloads,
        2,
        reason: 'the reconnect must re-request the cover',
      );

      // the server can answer on the next reconnect: the cover must arrive
      repo.server[key] = pngBytes;
      connectivity.emit([ConnectivityResult.wifi]);
      await settle();
      expect(repo.downloads, 3);
      final info = await image.future;
      expect(info.image.width, 1);
    },
  );

  test('a successful load does not keep a retry registered', () async {
    final repo = startRepo(web: false);
    final key = CoverRepository.getKey('cover', 256);
    repo.server[key] = pngBytes;

    final provider = CoverImageProvider(
      repo,
      coverId: 'cover',
      resolution: 256,
    );
    provider.resolve(ImageConfiguration.empty);
    await settle();
    expect(repo.downloads, 1);

    connectivity.emit([ConnectivityResult.wifi]);
    await settle();
    expect(
      repo.downloads,
      1,
      reason: 'a loaded cover must not stay registered',
    );
  });
}
