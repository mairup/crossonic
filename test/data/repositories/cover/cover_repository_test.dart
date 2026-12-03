/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io' as io;

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/cover/cover_image_provider.dart';
import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/cover/web_helper.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:drift/native.dart';
import 'package:file/memory.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    hide FileSystem;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class TestCoverRepository extends CoverRepository {
  FileInfo? cached;
  Future<FileInfo> Function()? download;
  int downloads = 0;
  final List<String> removed = [];

  TestCoverRepository({
    required super.authRepository,
    required super.subsonicRepository,
    required super.database,
    super.persistBytesInRow,
    super.fs,
  });

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async => cached;

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) {
    downloads++;
    return download!();
  }

  @override
  Future<void> removeFile(String key) async => removed.add(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fs = MemoryFileSystem();
  final key = CoverRepository.getKey("cover", 256);
  // the repository treats an empty or missing cache file as a dead entry and
  // fetches again, so a cached file must be a real readable file
  final cachedFile = fs.file("cached")
    ..createSync(recursive: true)
    ..writeAsBytesSync([1, 2, 3]);
  final downloadedFile = fs.file("downloaded")
    ..createSync(recursive: true)
    ..writeAsBytesSync([4, 5, 6]);

  late Database db;
  late TestCoverRepository repository;

  FileInfo info(
    FileSource source, {
    required bool expired,
    int statusCode = 200,
  }) => FileInfo(
    source == FileSource.Cache ? cachedFile : downloadedFile,
    source,
    DateTime.now().add(Duration(hours: expired ? -1 : 1)),
    key,
    statusCode: statusCode,
  );

  bool tracked(CoverImageProvider provider) =>
      PaintingBinding.instance.imageCache.statusForKey(provider).tracked;

  // leaves the provider pending in the image cache
  Future<CoverImageProvider> trackProvider({
    CoverRepository? repo,
    String coverId = "cover",
    int resolution = 256,
  }) async {
    final target = repo ?? repository;
    final provider = CoverImageProvider(
      target,
      coverId: coverId,
      resolution: resolution,
    );
    if (target is TestCoverRepository) {
      target.download = () => Completer<FileInfo>().future;
    }
    provider.resolve(ImageConfiguration.empty);
    await Future.delayed(Duration.zero);
    expect(tracked(provider), isTrue);
    return provider;
  }

  Future<Completer<FileInfo>> loadExpired() async {
    final refresh = Completer<FileInfo>();
    repository.cached = info(FileSource.Cache, expired: true);
    repository.download = () => refresh.future;
    repository.downloads = 0;
    expect(await repository.loadCoverFile("cover", 256), cachedFile);
    return refresh;
  }

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel("plugins.flutter.io/path_provider"),
          (_) async => "/cache",
        );
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(true);
    db = Database(NativeDatabase.memory());
    repository = TestCoverRepository(
      authRepository: auth,
      subsonicRepository: MockSubsonicRepository(),
      database: db,
    );
    await Future.delayed(Duration.zero);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() async {
    await db.close();
  });

  test("downloads when nothing is cached", () async {
    repository.download = () async => info(FileSource.Online, expired: false);

    final file = await repository.loadCoverFile("cover", 256);

    expect(file, downloadedFile);
    expect(repository.downloads, 1);
  });

  test("returns a valid cached file without downloading", () async {
    repository.cached = info(FileSource.Cache, expired: false);

    final file = await repository.loadCoverFile("cover", 256);
    await Future.delayed(Duration.zero);

    expect(file, cachedFile);
    expect(repository.downloads, 0);
  });

  test(
    "returns an expired cached file without waiting for the refresh",
    () async {
      final refresh = await loadExpired();

      expect(repository.downloads, 1);
      refresh.complete(
        info(FileSource.Online, expired: false, statusCode: 304),
      );
    },
  );

  test("loadCoverBytes returns expired cached bytes and triggers background refresh", () async {
    final provider = await trackProvider();
    final refresh = Completer<FileInfo>();
    repository.cached = info(FileSource.Cache, expired: true);
    repository.download = () => refresh.future;
    repository.downloads = 0;

    final bytes = await repository.loadCoverBytes("cover", 256);

    expect(bytes, [1, 2, 3]);
    expect(repository.downloads, 1);

    refresh.complete(info(FileSource.Online, expired: false));
    await Future.delayed(Duration.zero);
    expect(tracked(provider), isFalse);
  });

  test("evicts the decoded cover when the refresh brings a new file", () async {
    final provider = await trackProvider();
    final refresh = await loadExpired();

    refresh.complete(info(FileSource.Online, expired: false));
    await Future.delayed(Duration.zero);

    expect(tracked(provider), isFalse);
  });

  test(
    "keeps the decoded cover when the server answers not modified",
    () async {
      final provider = await trackProvider();
      final refresh = await loadExpired();

      refresh.complete(
        info(FileSource.Online, expired: false, statusCode: 304),
      );
      await Future.delayed(Duration.zero);

      expect(tracked(provider), isTrue);
    },
  );

  test("keeps the cached cover when the refresh fails", () async {
    final provider = await trackProvider();
    final refresh = await loadExpired();

    refresh.completeError(Exception("offline"));
    await Future.delayed(Duration.zero);

    expect(tracked(provider), isTrue);
    expect(repository.removed, isEmpty);
  });

  test("removes the cached cover when the refresh returns 404", () async {
    final provider = await trackProvider();
    final refresh = await loadExpired();

    refresh.completeError(const HttpExceptionWithStatus(404, "not found"));
    await Future.delayed(Duration.zero);

    expect(repository.removed, [key]);
    expect(tracked(provider), isFalse);
  });

  test("formatHttpDate matches RFC 1123 HttpDate.format", () {
    final dates = [
      DateTime.utc(2026, 12, 3, 18, 56, 13),
      DateTime.utc(2024, 1, 1, 0, 0, 0),
      DateTime.utc(2025, 7, 9, 5, 4, 3),
      DateTime(2026, 6, 15, 14, 30, 5),
    ];
    for (final date in dates) {
      expect(formatHttpDate(date), io.HttpDate.format(date));
    }
  });

  test("invalidateCover matches exact coverId delimiter and evicts web cache & imageCache", () async {
    final memFs = MemoryFileSystem();
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(true);
    final webRepo = CoverRepository(
      authRepository: auth,
      subsonicRepository: MockSubsonicRepository(),
      database: db,
      persistBytesInRow: true,
      fs: memFs,
    );

    await webRepo.putCover("1", [1, 2, 3], size: 256);
    await webRepo.putCover("10", [4, 5, 6], size: 256);
    // Populate _memCache for both
    expect(
      await webRepo.getFileFromCache(CoverRepository.getKey("1", 256)),
      isNotNull,
    );
    expect(
      await webRepo.getFileFromCache(CoverRepository.getKey("10", 256)),
      isNotNull,
    );

    final provider1 = CoverImageProvider(
      webRepo,
      coverId: "1",
      resolution: 256,
    );
    final provider10 = CoverImageProvider(
      webRepo,
      coverId: "10",
      resolution: 256,
    );
    provider1.resolve(ImageConfiguration.empty);
    provider10.resolve(ImageConfiguration.empty);
    await Future.delayed(Duration.zero);

    await webRepo.invalidateCover("1");

    // "1" is completely gone from DB, MemoryFileSystem, _memCache, and imageCache
    expect(
      await webRepo.getFileFromCache(CoverRepository.getKey("1", 256)),
      isNull,
    );
    expect(await (await webRepo.cacheFile("1", 256)).exists(), isFalse);
    expect(tracked(provider1), isFalse);

    // "10" must NOT be affected by invalidating "1"
    final kept = await webRepo.getFileFromCache(
      CoverRepository.getKey("10", 256),
    );
    expect(kept, isNotNull);
    expect(await kept!.file.readAsBytes(), [4, 5, 6]);
  });

  test("putCover evicts memCache, stale sizes, and CoverImageProvider for updated covers", () async {
    final memFs = MemoryFileSystem();
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(true);
    final repo = CoverRepository(
      authRepository: auth,
      subsonicRepository: MockSubsonicRepository(),
      database: db,
      persistBytesInRow: true,
      fs: memFs,
    );

    await repo.putCover("folder-xyz", [1, 1, 1], size: 1024);
    await repo.putCover("local:folder-xyz", [2, 2, 2], size: 256, evict: false);
    expect(
      await repo.getFileFromCache(
        CoverRepository.getKey("local:folder-xyz", 256),
      ),
      isNotNull,
    );

    final provider = CoverImageProvider(
      repo,
      coverId: "local:folder-xyz",
      resolution: 256,
    );
    provider.resolve(ImageConfiguration.empty);
    await Future.delayed(Duration.zero);

    // Updating the unscoped folder cover must evict both its own cache and
    // any cached local-scoped thumbnail variants + decoded ImageCache entry.
    await repo.putCover("folder-xyz", [9, 9, 9], size: 1024);

    expect(tracked(provider), isFalse);
    expect(
      await repo.getFileFromCache(
        CoverRepository.getKey("local:folder-xyz", 256),
      ),
      isNull,
    );
    expect(await repo.readCoverBytes("local:folder-xyz", 1024), [9, 9, 9]);
  });

  test("urlToKey re-scopes cover URLs matching known servers", () {
    final auth = MockAuthRepository();
    when(() => auth.isAuthenticated).thenReturn(true);
    when(() => auth.servers).thenReturn([
      ServerConfig(
        id: AuthRepository.localServerId,
        label: "Local",
        uri: AuthRepository.localServerUri,
        isLocal: true,
      ),
      ServerConfig(
        id: "srv-root",
        label: "Root",
        uri: Uri.parse("https://music.example.com"),
      ),
      ServerConfig(
        id: "srv-sub",
        label: "Subpath",
        uri: Uri.parse("https://music.example.com/navidrome"),
      ),
      ServerConfig(
        id: "srv-port",
        label: "Custom port",
        uri: Uri.parse("http://192.168.1.5:4533"),
      ),
    ]);
    when(() => auth.isServerAuthenticated(any())).thenReturn(true);

    final repo = CoverRepository(
      authRepository: auth,
      subsonicRepository: MockSubsonicRepository(),
      database: db,
      persistBytesInRow: true,
      fs: MemoryFileSystem(),
    );

    expect(
      repo.urlToKey(
        "https://music.example.com/rest/getCoverArt?id=al-1&size=512&u=bob",
      ),
      "srv-root:al-1\t512",
    );
    expect(
      repo.urlToKey(
        "https://music.example.com/navidrome/rest/getCoverArt?id=al-1&size=256",
      ),
      "srv-sub:al-1\t256",
    );
    expect(
      repo.urlToKey("http://192.168.1.5:4533/rest/getCoverArt?id=42"),
      "srv-port:42\t512",
    );
    expect(
      repo.urlToKey("local://local/rest/getCoverArt?id=uuid-1&size=128"),
      "local:uuid-1\t128",
    );
    // Already scoped id is not double-scoped
    expect(
      repo.urlToKey(
        "https://music.example.com/rest/getCoverArt?id=srv-root:al-1&size=512",
      ),
      "srv-root:al-1\t512",
    );
    // Unknown server keeps raw id
    expect(
      repo.urlToKey(
        "https://unknown.example.com/rest/getCoverArt?id=99&size=64",
      ),
      "99\t64",
    );
    // Non-URL key passes through unchanged
    expect(repo.urlToKey("srv-root:al-1\t256"), "srv-root:al-1\t256");
  });

  group("cache cleanup at startup", () {
    // The mocked application cache directory has no covers/ subdirectory: that
    // is the normal first-run state (and reproduced here on purpose), so cache
    // cleanup must not throw while the directory does not exist.
    TestCoverRepository startRepository() {
      final auth = MockAuthRepository();
      when(() => auth.isAuthenticated).thenReturn(true);
      return TestCoverRepository(
        authRepository: auth,
        subsonicRepository: MockSubsonicRepository(),
        database: db,
      );
    }

    test("tolerates a missing cover cache directory", () async {
      // A throwing constructor cleanup would surface as an unhandled async
      // error and fail this test.
      startRepository();
      await pumpEventQueue();

      expect(await db.managers.coverCacheTable.count(), 0);
    });

    test(
      "drops stale incomplete rows while the directory is missing",
      () async {
        await db.managers.coverCacheTable.create(
          (o) => o(
            coverId: "stale",
            size: 256,
            fileFullyWritten: false,
            downloadTime: DateTime.now().subtract(const Duration(minutes: 5)),
            validTill: DateTime.now(),
            fileSizeKB: 10,
          ),
        );
        expect(await db.managers.coverCacheTable.count(), 1);

        startRepository();
        await pumpEventQueue();

        expect(await db.managers.coverCacheTable.count(), 0);
      },
    );
  });
}
