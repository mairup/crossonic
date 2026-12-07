/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/models/scan_status_model.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockSongRepository extends Mock implements SongRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

final localServer = ServerConfig(
  id: AuthRepository.localServerId,
  label: "Local library",
  uri: Uri.parse("local://"),
  isLocal: true,
);

ServerConfig server(String id, String host) => ServerConfig(
  id: id,
  label: id,
  uri: Uri.parse("https://$host"),
);

Connection connection(String host) => Connection(
  baseUri: Uri.parse("https://$host/rest"),
  auth: EmptyAuth(),
  supportsPost: false,
  serverId: host,
);

ScanStatusModel status({required bool scanning, int count = 0}) =>
    ScanStatusModel(
      scanning: scanning,
      count: count,
      lastScan: null,
      startTime: null,
      fullScan: null,
      scanType: null,
    );

void main() {
  setUpAll(() {
    registerFallbackValue(status(scanning: false));
    registerFallbackValue(connection("fallback.example"));
  });

  late MockAuthRepository auth;
  late MockSubsonicService service;
  late SubsonicRepository repository;

  setUp(() {
    auth = MockAuthRepository();
    service = MockSubsonicService();
    repository = SubsonicRepository(
      authRepository: auth,
      subsonicService: service,
      favoritesRepository: MockFavoritesRepository(),
      songRepository: MockSongRepository(),
      musicFoldersRepository: MockMusicFoldersRepository(),
    );
  });

  void stubServer(String id, String host, {bool authenticated = true}) {
    when(() => auth.isServerAuthenticated(id)).thenReturn(authenticated);
    when(() => auth.connectionFor(id)).thenReturn(connection(host));
  }

  test("rescanServers asks every authenticated real server to scan", () async {
    when(() => auth.servers)
        .thenReturn([localServer, server("srvA", "a.example")]);
    stubServer("srvA", "a.example");
    when(
      () => service.getScanStatus(any()),
    ).thenAnswer((_) async => Result.ok(status(scanning: false)));
    when(
      () => service.startScan(any(), fullScan: false),
    ).thenAnswer((_) async => Result.ok(status(scanning: true)));

    final started = await repository.rescanServers();

    expect(started, 1, reason: "one real server was asked to scan");
    final captured =
        verify(() => service.startScan(captureAny(), fullScan: false))
            .captured
            .single as Connection;
    expect(captured.baseUri.host, "a.example");
  });

  test("rescanServers skips the local source and unauthenticated servers", () async {
    when(() => auth.servers).thenReturn([
      localServer,
      server("srvA", "a.example"),
      server("srvB", "b.example"),
    ]);
    stubServer("srvA", "a.example");
    stubServer("srvB", "b.example", authenticated: false);
    when(
      () => service.getScanStatus(any()),
    ).thenAnswer((_) async => Result.ok(status(scanning: false)));
    when(
      () => service.startScan(any(), fullScan: false),
    ).thenAnswer((_) async => Result.ok(status(scanning: true)));

    final started = await repository.rescanServers();

    expect(started, 1);
    final captured =
        verify(() => service.getScanStatus(captureAny())).captured.single
            as Connection;
    expect(captured.baseUri.host, "a.example");
  });

  test("rescanServers does not stack a scan on a server already scanning", () async {
    when(() => auth.servers).thenReturn([server("srvA", "a.example")]);
    stubServer("srvA", "a.example");
    when(
      () => service.getScanStatus(any()),
    ).thenAnswer((_) async => Result.ok(status(scanning: true, count: 3)));

    final started = await repository.rescanServers();

    expect(started, 0, reason: "an in-flight scan is not started again");
    verifyNever(
      () => service.startScan(any(), fullScan: any(named: "fullScan")),
    );
  });

  test("rescanServers tolerates one unreachable server and keeps the others", () async {
    when(() => auth.servers).thenReturn([
      server("srvA", "a.example"),
      server("srvB", "b.example"),
    ]);
    stubServer("srvA", "a.example");
    stubServer("srvB", "b.example");
    when(() => service.getScanStatus(any())).thenAnswer((invocation) async {
      final con = invocation.positionalArguments.single as Connection;
      if (con.baseUri.host == "a.example") {
        return Result.error(Exception("unreachable"));
      }
      return Result.ok(status(scanning: false));
    });
    when(
      () => service.startScan(any(), fullScan: false),
    ).thenAnswer((_) async => Result.ok(status(scanning: true)));

    final started = await repository.rescanServers();

    expect(started, 1, reason: "the reachable server was still rescanned");
    final captured =
        verify(() => service.startScan(captureAny(), fullScan: false))
            .captured
            .single as Connection;
    expect(captured.baseUri.host, "b.example");
  });

  test("rescanServers with no real servers starts nothing", () async {
    when(() => auth.servers).thenReturn([localServer]);

    final started = await repository.rescanServers();

    expect(started, 0);
    verifyNever(() => service.getScanStatus(any()));
    verifyNever(
      () => service.startScan(any(), fullScan: any(named: "fullScan")),
    );
  });

  test(
    "rescanServers bounds a dead server by the budget and still rescans the "
    "alive one",
    () async {
      when(() => auth.servers).thenReturn([
        server("srvDead", "dead.example"),
        server("srvAlive", "alive.example"),
      ]);
      stubServer("srvDead", "dead.example");
      stubServer("srvAlive", "alive.example");
      // the dead server's status check never answers: only the budget ends it
      final never = Completer<Result<ScanStatusModel>>();
      when(() => service.getScanStatus(any())).thenAnswer((invocation) async {
        final con = invocation.positionalArguments.single as Connection;
        if (con.baseUri.host == "dead.example") return never.future;
        return Result.ok(status(scanning: false));
      });
      when(
        () => service.startScan(any(), fullScan: false),
      ).thenAnswer((_) async => Result.ok(status(scanning: true)));

      const budget = Duration(milliseconds: 300);
      final sw = Stopwatch()..start();
      final started = await repository.rescanServers(budget: budget);
      sw.stop();

      expect(started, 1, reason: "the reachable server was still rescanned");
      expect(
        sw.elapsed,
        lessThan(budget * 3),
        reason:
            "the dead leg is bounded by the budget, not the 15 s HTTP timeout",
      );
      final captured =
          verify(() => service.startScan(captureAny(), fullScan: false))
              .captured
              .single as Connection;
      expect(captured.baseUri.host, "alive.example");
    },
  );

  test("rescanServers runs the server legs concurrently", () async {
    when(() => auth.servers).thenReturn([
      server("srvA", "a.example"),
      server("srvB", "b.example"),
    ]);
    stubServer("srvA", "a.example");
    stubServer("srvB", "b.example");
    // both servers answer slowly (150 ms per call): sequential legs would
    // take 2 x (150 + 150) ms, concurrent legs ~300 ms
    when(() => service.getScanStatus(any())).thenAnswer((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return Result.ok(status(scanning: false));
    });
    when(() => service.startScan(any(), fullScan: false)).thenAnswer(
      (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        return Result.ok(status(scanning: true));
      },
    );

    final sw = Stopwatch()..start();
    final started = await repository.rescanServers(
      budget: const Duration(seconds: 5),
    );
    sw.stop();

    expect(started, 2);
    expect(
      sw.elapsed,
      lessThan(const Duration(milliseconds: 450)),
      reason: "the two legs overlap instead of summing",
    );
  });
}
