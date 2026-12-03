/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/encrypted_storage.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/local_subsonic_service.dart';
import 'package:crossonic/data/repositories/scrobble/scrobbler.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/auth.dart';
import 'package:crossonic/data/services/opensubsonic/composite_subsonic_service.dart';
import 'package:crossonic/data/services/opensubsonic/models/opensubsonic_extension_model.dart';
import 'package:crossonic/data/services/opensubsonic/models/server_info.dart';
import 'package:crossonic/utils/result.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:rxdart/rxdart.dart';

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class InMemoryEncryptedStorage implements EncryptedStorage {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> delete(String key) async => _values.remove(key);

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

/// The composite service of the real path: the auth handshake of the remote
/// server is stubbed so a signed-in server exists (the queue only flushes when
/// the app is authenticated), every submitted scrobble is recorded, and the
/// local half is the real [LocalSubsonicService] over the indexed fixture.
class RecordingSubsonicService extends CompositeSubsonicService {
  final List<({String serverId, String songId, int listenMs})> submitted = [];

  RecordingSubsonicService({required super.localServerId, required super.local});

  @override
  Future<Result<ServerInfo>> fetchServerInfo(Uri baseUri) async => Result.ok(
    ServerInfo(
      serverVersion: "1.0.0",
      isOpenSubsonic: true,
      subsonicVersion: "1.16.1",
      type: "navidrome",
      isCrossonic: false,
      crossonicVersion: null,
    ),
  );

  @override
  Future<Result<void>> ping(Connection con) async => const Result.ok(null);

  @override
  Future<Result<Iterable<OpenSubsonicExtensionModel>>>
  getOpenSubsonicExtensions(Connection con) async =>
      const Result.ok(<OpenSubsonicExtensionModel>[]);

  @override
  Future<Result<void>> scrobble(
    Connection con,
    Iterable<({String songId, DateTime time, Duration listenDuration})>
    scrobbles,
    bool submission,
    bool includeListenDuration,
  ) {
    if (submission) {
      for (final s in scrobbles) {
        submitted.add((
          serverId: con.serverId ?? "",
          songId: s.songId,
          listenMs: s.listenDuration.inMilliseconds,
        ));
      }
    }
    return super.scrobble(con, scrobbles, submission, includeListenDuration);
  }
}

const fixturePath = 'test/fixtures/local_library';
const alphaPath = 'Test Artist/Second Album (2021)/01 - Alpha.mp3';
const betaPath = 'Test Artist/Second Album (2021)/02 - Beta.ogg';

void copyDirectory(Directory source, Directory destination) {
  destination.createSync(recursive: true);
  for (final entry in source.listSync()) {
    final target = p.join(destination.path, p.basename(entry.path));
    if (entry is Directory) {
      copyDirectory(entry, Directory(target));
    } else if (entry is File) {
      File(target).writeAsBytesSync(entry.readAsBytesSync());
    }
  }
}

Song makeSong(String id, Duration duration) => Song(
  id: id,
  coverId: 'c',
  title: 'T',
  displayArtist: 'A',
  artists: const [],
  album: null,
  genres: const [],
  duration: duration,
  bpm: null,
  trackNr: null,
  discNr: null,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
);

/// The scrobble queue for local songs, driven through the real path: a real
/// indexed local library, the real local compatibility service behind the real
/// composite service, a real [AuthRepository] and a real [Scrobbler].
///
/// The Scrobbler is the only owner of the queue, so one played local song is
/// exactly one row, and the flush submits it exactly once.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory music;
  late db.Database database;
  late RecordingSubsonicService subsonic;
  late AuthRepository auth;
  late BehaviorSubject<Song?> currentSubject;
  late BehaviorSubject<PlaybackStatus> statusSubject;
  late Scrobbler scrobbler;

  /// The uuid the local library indexed for [path].
  Future<String> uuidOf(String path) async {
    final rows = await (database.select(
      database.localSongsTable,
    )..where((t) => t.path.equals(path))).get();
    expect(rows, hasLength(1), reason: 'expected one indexed row for $path');
    return rows.single.uuid;
  }

  Future<List<db.ScrobbleTableData>> queueRows() =>
      database.select(database.scrobbleTable).get();

  /// Plays the local song [rawId] for [listen] and stops: the stop writes the
  /// listen duration into the queue row, the next song change runs the flush.
  Future<void> playAndStop(String rawId, Duration listen) async {
    currentSubject.add(
      makeSong(scopeId(AuthRepository.localServerId, rawId), listen * 2),
    );
    await pumpEventQueue();
    statusSubject.add(PlaybackStatus.playing);
    await pumpEventQueue();
    await Future.delayed(listen);
    statusSubject.add(PlaybackStatus.stopped);
    await pumpEventQueue();
    currentSubject.add(null);
    await pumpEventQueue();
  }

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('scrobble_local_play');
    music = Directory(p.join(temp.path, 'music'));
    copyDirectory(Directory(fixturePath), music);
    database = db.Database(NativeDatabase.memory());
    final library = LocalLibrarySource(database: database, folder: music.path);
    final local = LocalSubsonicService(database: database, library: library);
    await library.scan();

    subsonic = RecordingSubsonicService(
      localServerId: AuthRepository.localServerId,
      local: local,
    );
    auth = AuthRepository(
      openSubsonicService: subsonic,
      keyValueRepository: KeyValueRepository(database: database),
      database: database,
      storage: InMemoryEncryptedStorage(),
    );
    await auth.loadState();
    // the queue only flushes to an authenticated app, so a real server is
    // registered and signed in; the local source is registered on every start
    await auth.connect(Uri.parse('https://server.example.com'));
    await auth.loginUsernamePassword('user', 'pass');
    expect(auth.isAuthenticated, isTrue);

    currentSubject = BehaviorSubject<Song?>.seeded(null);
    statusSubject = BehaviorSubject<PlaybackStatus>.seeded(
      PlaybackStatus.stopped,
    );
    final queue = MockQueueManager();
    final player = MockPlayerManager();
    final playback = MockPlaybackManager();
    when(() => playback.queue).thenReturn(queue);
    when(() => playback.player).thenReturn(player);
    when(() => queue.current).thenAnswer((_) => currentSubject.stream);
    when(() => player.playbackStatus).thenAnswer((_) => statusSubject.stream);

    scrobbler = Scrobbler.enable(
      playbackManager: playback,
      database: database,
      authRepository: auth,
      subsonicService: subsonic,
    );
  });

  tearDown(() async {
    scrobbler.dispose();
    await currentSubject.close();
    await statusSubject.close();
    await database.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test(
    'playing a local song queues exactly one scrobble row',
    () async {
      final alpha = await uuidOf(alphaPath);
      final scopedAlpha = scopeId(AuthRepository.localServerId, alpha);
      final playStart = DateTime.now();

      currentSubject.add(makeSong(scopedAlpha, const Duration(seconds: 200)));
      await pumpEventQueue();
      statusSubject.add(PlaybackStatus.playing);
      await pumpEventQueue();

      final rows = await queueRows();
      expect(rows, hasLength(1), reason: 'one play must queue exactly one row');
      expect(rows.single.songId, scopedAlpha);
      expect(
        rows.single.startTime.isAfter(playStart.subtract(const Duration(seconds: 1))),
        isTrue,
      );
      expect(rows.single.songDurationMs, 200000);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'the flush submits one scrobble per played local song',
    () async {
      final alpha = await uuidOf(alphaPath);
      final beta = await uuidOf(betaPath);

      await playAndStop(alpha, const Duration(milliseconds: 1100));

      // the composite receives the raw uuid, not the scoped queue id
      final flushed = subsonic.submitted.where((s) => s.songId == alpha);
      expect(flushed, hasLength(1), reason: 'one play must be submitted once');
      expect(flushed.single.serverId, AuthRepository.localServerId);
      expect(flushed.single.listenMs, greaterThan(1000));
      expect(await queueRows(), isEmpty, reason: 'the queue flushes what it sent');

      await playAndStop(beta, const Duration(milliseconds: 1100));

      expect(subsonic.submitted.where((s) => s.songId == alpha), hasLength(1));
      expect(subsonic.submitted.where((s) => s.songId == beta), hasLength(1));
      expect(await queueRows(), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
