import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/library/multi_source_library.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/server_support.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/ui/songs/songs_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockServerSupport extends Mock implements ServerSupport {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

class MockSongRepository extends Mock implements SongRepository {}

class MockAuthRepository extends Mock implements AuthRepository {}

/// A second source for the merged-read tests: the local source plus one
/// authenticated server, both contributing to the merged list.
final localServer = ServerConfig(
  id: AuthRepository.localServerId,
  label: "Local library",
  uri: Uri.parse("local://"),
  isLocal: true,
);

ServerConfig remoteServer(String id) => ServerConfig(
  id: id,
  label: id,
  uri: Uri.parse("https://$id.example"),
);

Song makeSong(String id) => Song(
      id: id,
      coverId: 'cover-$id',
      title: 'Song $id',
      displayArtist: 'Artist',
      artists: const [],
      album: null,
      genres: const [],
      duration: null,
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

void main() {
  setUpAll(() {
    registerFallbackValue(SongsSortMode.random);
    registerFallbackValue(<String>[]);
    registerFallbackValue(<Song>[]);
  });

  late MockSubsonicRepository subsonic;
  late MockMusicFoldersRepository musicFolders;
  late MockServerSupport supports;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockSongDownloader songDownloader;
  late MockSongRepository songRepository;
  late StreamController<void> debounced;

  void stubGetRandomSongs({List<Song>? songs}) {
    // Stub with 3 named args (used by _fetch: count, offset, seed)
    when(
      () => subsonic.getRandomSongs(
        count: any(named: 'count'),
        offset: any(named: 'offset'),
        seed: any(named: 'seed'),
      ),
    ).thenAnswer((_) async => Result.ok(songs ?? <Song>[]));
    // Stub with 1 named arg (used by shuffle: only count)
    when(
      () => subsonic.getRandomSongs(count: any(named: 'count')),
    ).thenAnswer((_) async => Result.ok(songs ?? <Song>[]));
  }

  setUp(() {
    subsonic = MockSubsonicRepository();
    musicFolders = MockMusicFoldersRepository();
    supports = MockServerSupport();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    songDownloader = MockSongDownloader();
    songRepository = MockSongRepository();
    debounced = StreamController<void>.broadcast();

    when(() => songRepository.localFavoriteSongs())
        .thenAnswer((_) async => <Song>[]);

    when(() => musicFolders.debounced).thenAnswer((_) => debounced.stream);
    when(() => subsonic.supports).thenReturn(supports);
    when(() => supports.randomSeed).thenReturn(false);
    when(() => supports.emptySearchString).thenReturn(true);
    when(() => supports.getSongs).thenReturn(false);

    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => player.playOnNextMediaChange()).thenReturn(null);
    when(() => queue.replace(any())).thenAnswer((_) async {});
    when(() => queue.addAll(any(), any())).thenAnswer((_) async {});

    stubGetRandomSongs();
    when(
      () => subsonic.search(
        any(),
        songCount: any(named: 'songCount'),
        songOffset: any(named: 'songOffset'),
        albumCount: any(named: 'albumCount'),
        artistCount: any(named: 'artistCount'),
      ),
    ).thenAnswer(
      (_) async => const Result.ok((
        songs: <Song>[],
        albums: <Album>[],
        artists: <Artist>[],
      )),
    );
    when(() => subsonic.getStarredSongs())
        .thenAnswer((_) async => const Result.ok(<Song>[]));
    when(
      () => subsonic.getSongsByGenre(
        any(),
        count: any(named: 'count'),
        offset: any(named: 'offset'),
      ),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
    when(
      () => subsonic.getSongs(
        count: any(named: 'count'),
        genres: any(named: 'genres'),
        sort: any(named: 'sort'),
      ),
    ).thenAnswer((_) async => const Result.ok(<Song>[]));
  });

  tearDown(() async {
    await debounced.close();
  });

  SongsViewModel buildViewModel({
    SongsPageMode mode = SongsPageMode.random,
    String? initialSeed,
  }) =>
      SongsViewModel(
        subsonic: subsonic,
        playbackManager: playback,
        songDownloader: songDownloader,
        songRepository: songRepository,
        mode: mode,
        musicFolders: musicFolders,
        initialSeed: initialSeed,
      );

  group('constructor', () {
    test('throws when mode is genre', () {
      expect(
        () => SongsViewModel(
          subsonic: subsonic,
          playbackManager: playback,
          songDownloader: songDownloader,
          songRepository: songRepository,
          mode: SongsPageMode.genre,
          musicFolders: musicFolders,
        ),
        throwsException,
      );
    });

    test('mode=all when !supportsAllMode falls back to random', () async {
      when(() => supports.emptySearchString).thenReturn(false);

      final vm = buildViewModel(mode: SongsPageMode.all);
      await Future.delayed(Duration.zero);

      expect(vm.mode, SongsPageMode.random);
      verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).called(1);
      verifyNever(
        () => subsonic.search(
          any(),
          songCount: any(named: 'songCount'),
          songOffset: any(named: 'songOffset'),
          albumCount: any(named: 'albumCount'),
          artistCount: any(named: 'artistCount'),
        ),
      );
    });

    test('initialSeed primes the first random fetch when randomSeed supported',
        () async {
      when(() => supports.randomSeed).thenReturn(true);

      final vm = buildViewModel(
        mode: SongsPageMode.random,
        initialSeed: 'my-seed',
      );
      await Future.delayed(Duration.zero);

      final seeds = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: captureAny(named: 'seed'),
        ),
      ).captured;
      expect(seeds.single, 'my-seed');
      expect(vm.status, FetchStatus.success);
    });

    test('initialSeed ignored when randomSeed unsupported', () async {
      when(() => supports.randomSeed).thenReturn(false);

      buildViewModel(mode: SongsPageMode.random, initialSeed: 'my-seed');
      await Future.delayed(Duration.zero);

      final seeds = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: captureAny(named: 'seed'),
        ),
      ).captured;
      expect(seeds.single, isNull);
    });
  });

  group('mode setter', () {
    test('changing mode re-fetches in the new mode', () async {
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);

      vm.mode = SongsPageMode.favorites;
      await Future.delayed(Duration.zero);

      expect(vm.mode, SongsPageMode.favorites);
      verify(() => subsonic.getStarredSongs()).called(1);
    });

    test('setting mode=all falls back to random when unsupported', () async {
      when(() => supports.emptySearchString).thenReturn(false);
      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);

      vm.mode = SongsPageMode.all;
      await Future.delayed(Duration.zero);

      expect(vm.mode, SongsPageMode.random);
      verifyNever(
        () => subsonic.search(
          any(),
          songCount: any(named: 'songCount'),
          songOffset: any(named: 'songOffset'),
          albumCount: any(named: 'albumCount'),
          artistCount: any(named: 'artistCount'),
        ),
      );
    });

    test('setting mode=genre throws', () async {
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);

      expect(() => vm.mode = SongsPageMode.genre, throwsException);
    });
  });

  group('mode routing', () {
    test('random mode calls getRandomSongs', () async {
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).called(1);
    });

    test('all mode calls search with empty string', () async {
      final vm = buildViewModel(mode: SongsPageMode.all);
      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      final captured = verify(
        () => subsonic.search(
          captureAny(),
          songCount: any(named: 'songCount'),
          songOffset: any(named: 'songOffset'),
          albumCount: any(named: 'albumCount'),
          artistCount: any(named: 'artistCount'),
        ),
      ).captured;
      expect(captured.single, '');
    });

    test('favorites mode calls getStarredSongs', () async {
      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      verify(() => subsonic.getStarredSongs()).called(1);
    });

    test('genre constructor calls getSongsByGenre with correct genre', () async {
      final vm = SongsViewModel.genre(
        subsonic: subsonic,
        playbackManager: playback,
        songDownloader: songDownloader,
        songRepository: songRepository,
        musicFolders: musicFolders,
        genre: 'jazz',
      );
      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      final captured = verify(
        () => subsonic.getSongsByGenre(
          captureAny(),
          count: any(named: 'count'),
          offset: any(named: 'offset'),
        ),
      ).captured;
      expect(captured.single, 'jazz');
    });
  });

  group('offline favorites fallback', () {
    void stubFavoritesOffline() {
      when(() => subsonic.getStarredSongs())
          .thenAnswer((_) async => Result.error(Exception('no connection')));
    }

    test('a failed favorites fetch renders the local favorites', () async {
      stubFavoritesOffline();
      when(() => songRepository.localFavoriteSongs()).thenAnswer(
        (_) async => [makeSong('1'), makeSong('2')],
      );
      when(() => songDownloader.isDownloaded(any())).thenReturn(true);

      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);

      expect(vm.songs.map((s) => s.id), ['1', '2']);
      expect(vm.offline, isTrue);
      expect(vm.status, FetchStatus.success);
    });

    test('only downloaded songs are listed offline', () async {
      stubFavoritesOffline();
      when(() => songRepository.localFavoriteSongs()).thenAnswer(
        (_) async => [makeSong('1'), makeSong('2')],
      );
      when(() => songDownloader.isDownloaded('1')).thenReturn(true);
      when(() => songDownloader.isDownloaded('2')).thenReturn(false);

      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);

      expect(vm.songs.map((s) => s.id), ['1']);
    });

    test('a failed fetch with nothing downloaded keeps the failure state',
        () async {
      stubFavoritesOffline();

      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);

      expect(vm.songs, isEmpty);
      expect(vm.offline, isFalse);
      expect(vm.status, FetchStatus.failure);
      verify(() => songRepository.localFavoriteSongs()).called(1);
    });

    test('playing from the offline list queues the local songs, no server call',
        () async {
      stubFavoritesOffline();
      when(() => songRepository.localFavoriteSongs()).thenAnswer(
        (_) async => [makeSong('1')],
      );
      when(() => songDownloader.isDownloaded(any())).thenReturn(true);

      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);

      vm.play();

      final captured = verify(() => queue.replace(captureAny())).captured;
      expect((captured.single as List<Song>).map((s) => s.id), ['1']);
      verifyNever(() => subsonic.getStarredSongs());
    });

    test('a successful server fetch replaces the offline list', () async {
      stubFavoritesOffline();
      when(() => songRepository.localFavoriteSongs()).thenAnswer(
        (_) async => [makeSong('1')],
      );
      when(() => songDownloader.isDownloaded(any())).thenReturn(true);

      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);
      expect(vm.offline, isTrue);

      when(() => subsonic.getStarredSongs())
          .thenAnswer((_) async => Result.ok([makeSong('9')]));

      await vm.refresh();

      expect(vm.offline, isFalse);
      expect(vm.songs.map((s) => s.id), ['9']);
    });

    test('the fallback is favorites-only: a failed random fetch stays a failure',
        () async {
      when(() => supports.randomSeed).thenReturn(true);
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async => Result.error(Exception('no connection')));
      when(() => songRepository.localFavoriteSongs()).thenAnswer(
        (_) async => [makeSong('1')],
      );
      when(() => songDownloader.isDownloaded(any())).thenReturn(true);

      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);

      expect(vm.songs, isEmpty);
      expect(vm.offline, isFalse);
      expect(vm.status, FetchStatus.failure);
    });
  });

  group('nextPage', () {
    test('no-ops when _reachedEnd', () async {
      when(() => supports.randomSeed).thenReturn(true);
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero); // fewer than 500 songs -> _reachedEnd
      clearInteractions(subsonic);

      await vm.nextPage();

      verifyNever(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      );
    });

    test('no-ops for favorites mode', () async {
      final vm = buildViewModel(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);

      await vm.nextPage();

      verifyNever(() => subsonic.getStarredSongs());
    });

    test('no-ops for random without randomSeed support', () async {
      when(() => supports.randomSeed).thenReturn(false);
      stubGetRandomSongs(songs: List.generate(500, (i) => makeSong('$i')));
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);

      await vm.nextPage();

      verifyNever(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      );
    });

    test('loading guard: concurrent refresh calls result in a single fetch',
        () async {
      final completer = Completer<Result<Iterable<Song>>>();
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) => completer.future);

      final vm = buildViewModel(mode: SongsPageMode.random);
      await vm.refresh(); // status = loading; this no-ops

      completer.complete(const Result.ok([]));
      await Future.delayed(Duration.zero);

      verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).called(1);
    });

    test('pagination: first page offset=0, nextPage offset=500', () async {
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer(
        (_) async => Result.ok(List.generate(500, (i) => makeSong('$i'))),
      );

      when(() => supports.randomSeed).thenReturn(true);
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);

      final offsets1 = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: captureAny(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).captured;
      expect(offsets1.single, 0);

      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async => const Result.ok([]));
      await vm.nextPage();

      final offsets2 = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: captureAny(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).captured;
      expect(offsets2.single, 500);
    });
  });

  group('refresh seed', () {
    setUp(() {
      when(() => supports.randomSeed).thenReturn(true);
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async => const Result.ok([]));
    });

    test('refresh(keepSeed:true) passes the same seed', () async {
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);

      final seeds1 = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: captureAny(named: 'seed'),
        ),
      ).captured;
      final seed1 = seeds1.single;

      await vm.refresh(keepSeed: true);

      final seeds2 = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: captureAny(named: 'seed'),
        ),
      ).captured;
      expect(seeds2.single, equals(seed1));
    });

    test('refresh() without keepSeed generates a new seed', () async {
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);

      final seeds1 = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: captureAny(named: 'seed'),
        ),
      ).captured;
      final seed1 = seeds1.single;

      await vm.refresh();

      final seeds2 = verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: captureAny(named: 'seed'),
        ),
      ).captured;
      expect(seed1, isNotNull);
      expect(seeds2.single, isNotNull);
      expect(seeds2.single, isNot(equals(seed1)));
    });
  });

  group('success / failure', () {
    test('success populates songs, sets status, and notifies', () async {
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async =>
          Result.ok([makeSong('a'), makeSong('b'), makeSong('c')]));

      final vm = buildViewModel(mode: SongsPageMode.random);
      var notified = false;
      vm.addListener(() => notified = true);

      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      expect(vm.songs.length, 3);
      expect(notified, isTrue);
    });

    test('failure sets status to failure and notifies', () async {
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async => Result.error(Exception('nope')));

      final vm = buildViewModel(mode: SongsPageMode.random);
      final statuses = <FetchStatus>[];
      vm.addListener(() => statuses.add(vm.status));

      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.failure);
      expect(statuses, contains(FetchStatus.failure));
    });
  });

  group('shuffle', () {
    test(
        'random mode calls getRandomSongs(count:500), replaces queue, '
        'calls playOnNextMediaChange', () async {
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async =>
          Result.ok([makeSong('a'), makeSong('b')]));

      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);
      clearInteractions(player);
      clearInteractions(queue);

      when(() => subsonic.getRandomSongs(count: any(named: 'count')))
          .thenAnswer((_) async =>
              Result.ok([makeSong('s1'), makeSong('s2')]));

      final result = await vm.shuffle();

      expect(result, isA<Ok>());
      final countCaptured = verify(
        () => subsonic.getRandomSongs(count: captureAny(named: 'count')),
      ).captured;
      expect(countCaptured.single, 500);
      verify(() => player.playOnNextMediaChange()).called(1);
      verify(() => queue.replace(any())).called(1);
    });

    test('all mode also calls getRandomSongs(count:500)', () async {
      final vm = buildViewModel(mode: SongsPageMode.all);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);
      clearInteractions(player);
      clearInteractions(queue);

      when(() => subsonic.getRandomSongs(count: any(named: 'count')))
          .thenAnswer((_) async => Result.ok([makeSong('s')]));

      await vm.shuffle();

      verify(
        () => subsonic.getRandomSongs(count: any(named: 'count')),
      ).called(1);
    });

    test('genre + getSongs support calls getSongs(sort:random)', () async {
      when(() => supports.getSongs).thenReturn(true);
      when(
        () => subsonic.getSongsByGenre(
          any(),
          count: any(named: 'count'),
          offset: any(named: 'offset'),
        ),
      ).thenAnswer((_) async => Result.ok([makeSong('g')]));

      final vm = SongsViewModel.genre(
        subsonic: subsonic,
        playbackManager: playback,
        songDownloader: songDownloader,
        songRepository: songRepository,
        musicFolders: musicFolders,
        genre: 'rock',
      );
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);
      clearInteractions(player);
      clearInteractions(queue);

      when(
        () => subsonic.getSongs(
          count: any(named: 'count'),
          genres: any(named: 'genres'),
          sort: any(named: 'sort'),
        ),
      ).thenAnswer((_) async => Result.ok([makeSong('r')]));

      final result = await vm.shuffle();

      expect(result, isA<Ok>());
      final sortCaptured = verify(
        () => subsonic.getSongs(
          count: any(named: 'count'),
          genres: any(named: 'genres'),
          sort: captureAny(named: 'sort'),
        ),
      ).captured;
      expect(sortCaptured.single, SongsSortMode.random);
      verify(() => player.playOnNextMediaChange()).called(1);
      verify(() => queue.replace(any())).called(1);
    });

    test('genre without getSongs support shuffles local songs', () async {
      when(
        () => subsonic.getSongsByGenre(
          any(),
          count: any(named: 'count'),
          offset: any(named: 'offset'),
        ),
      ).thenAnswer(
        (_) async => Result.ok([makeSong('1'), makeSong('2'), makeSong('3')]),
      );

      final vm = SongsViewModel.genre(
        subsonic: subsonic,
        playbackManager: playback,
        songDownloader: songDownloader,
        songRepository: songRepository,
        musicFolders: musicFolders,
        genre: 'blues',
      );
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);
      clearInteractions(player);
      clearInteractions(queue);

      final result = await vm.shuffle();

      expect(result, isA<Ok>());
      verifyNever(
        () => subsonic.getSongs(
          count: any(named: 'count'),
          genres: any(named: 'genres'),
          sort: any(named: 'sort'),
        ),
      );
      verify(() => player.playOnNextMediaChange()).called(1);
      verify(() => queue.replace(any())).called(1);
    });
  });

  group('play', () {
    test('calls playOnNextMediaChange and replaces queue with loaded songs',
        () async {
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async =>
          Result.ok([makeSong('a'), makeSong('b')]));

      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);
      clearInteractions(player);
      clearInteractions(queue);

      vm.play();

      verify(() => player.playOnNextMediaChange()).called(1);
      verify(() => queue.replace(any())).called(1);
    });
  });

  group('addAllToQueue', () {
    test('calls queue.addAll with the loaded songs and given priority',
        () async {
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).thenAnswer((_) async => Result.ok([makeSong('a')]));

      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);
      clearInteractions(queue);

      vm.addAllToQueue(true);

      verify(() => queue.addAll(any(), true)).called(1);
    });
  });

  group('music folder debounced', () {
    test('triggers a refresh', () async {
      buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);

      debounced.add(null);
      await Future.delayed(Duration.zero);

      verify(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      ).called(1);
    });

    test('no longer refreshes after dispose', () async {
      final vm = buildViewModel(mode: SongsPageMode.random);
      await Future.delayed(Duration.zero);
      clearInteractions(subsonic);

      vm.dispose();
      debounced.add(null);
      await Future.delayed(Duration.zero);

      verifyNever(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          offset: any(named: 'offset'),
          seed: any(named: 'seed'),
        ),
      );
    });
  });

  // The home-linked modes read the merged library: the local source plus
  // every authenticated server as ONE list, paged stably, with a dead source
  // skipped and scoped ids preserved.
  group('merged reads (MultiSourceLibrary)', () {
    late MockAuthRepository auth;
    late MultiSourceLibrary library;

    setUp(() {
      auth = MockAuthRepository();
      library = MultiSourceLibrary(
        authRepository: auth,
        subsonicRepository: subsonic,
      );
      when(() => auth.servers).thenReturn([
        localServer,
        remoteServer('srvA'),
      ]);
      when(() => auth.isServerAuthenticated(any())).thenAnswer((inv) {
        final id = inv.positionalArguments.single as String;
        return id == 'srvA';
      });
    });

    SongsViewModel buildMerged({
      SongsPageMode mode = SongsPageMode.random,
      String? initialSeed,
    }) =>
        SongsViewModel(
          subsonic: subsonic,
          playbackManager: playback,
          songDownloader: songDownloader,
          songRepository: songRepository,
          mode: mode,
          musicFolders: musicFolders,
          initialSeed: initialSeed,
          library: library,
        );

    /// Stubs one source's random draw to return [count] songs carrying that
    /// source's scoped id. MPL draws with `count: offset + count` and no
    /// offset of its own, so the merged page is sliced afterwards.
    void stubRandom(String serverId, {bool fail = false}) {
      when(
        () => subsonic.getRandomSongs(
          count: any(named: 'count'),
          seed: any(named: 'seed'),
          serverId: serverId,
        ),
      ).thenAnswer((inv) async {
        if (fail) return Result.error(Exception('unreachable'));
        final count = inv.namedArguments[#count] as int? ?? 500;
        return Result.ok(
          List.generate(count, (i) => makeSong('$serverId:$i')),
        );
      });
    }

    void stubStarred(String serverId, {bool fail = false}) {
      when(
        () => subsonic.getStarredSongs(serverId: serverId),
      ).thenAnswer((_) async {
        if (fail) return Result.error(Exception('unreachable'));
        return Result.ok(
          List.generate(3, (i) => makeSong('$serverId:f$i')),
        );
      });
    }

    test(
      'random mode pages across two sources without duplicate rows',
      () async {
        when(() => supports.randomSeed).thenReturn(true);
        stubRandom(localServer.id);
        stubRandom('srvA');

        final vm = buildMerged(
          mode: SongsPageMode.random,
          initialSeed: 'seed',
        );
        await Future.delayed(Duration.zero);

        expect(vm.status, FetchStatus.success);
        expect(vm.songs.length, 500);
        final page0 = vm.songs.map((s) => s.id).toList();

        await vm.nextPage();
        await Future.delayed(Duration.zero);

        expect(vm.songs.length, 1000);
        final allIds = vm.songs.map((s) => s.id).toList();
        // the second page continues the merged order and repeats nothing
        expect(allIds.toSet().length, 1000);
        expect(allIds.sublist(0, 500), page0);
        expect(allIds.skip(500).toSet().intersection(page0.toSet()), isEmpty);
      },
    );

    test('favorites mode merges the starred songs of both sources', () async {
      stubStarred(localServer.id);
      stubStarred('srvA');

      final vm = buildMerged(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      // 3 from each source, merged into one list with no duplicates
      expect(vm.songs.length, 6);
      expect(vm.songs.map((s) => s.id).toSet().length, 6);
    });

    test('a dead second server still shows the living source', () async {
      stubRandom(localServer.id);
      stubRandom('srvA', fail: true);

      final vm = buildMerged(
        mode: SongsPageMode.random,
        initialSeed: 'seed',
      );
      await Future.delayed(Duration.zero);

      expect(vm.status, FetchStatus.success);
      expect(vm.songs, isNotEmpty);
      expect(
        vm.songs.every((s) => s.id.startsWith('${localServer.id}:')),
        isTrue,
      );
    });

    test(
      'favorites fall back to local downloads when every source failed',
      () async {
        stubStarred(localServer.id, fail: true);
        stubStarred('srvA', fail: true);
        when(
          () => songRepository.localFavoriteSongs(),
        ).thenAnswer((_) async => [makeSong('dl:1')]);
        when(() => songDownloader.isDownloaded(any())).thenReturn(true);

        final vm = buildMerged(mode: SongsPageMode.favorites);
        await Future.delayed(Duration.zero);

        expect(vm.status, FetchStatus.success);
        expect(vm.offline, isTrue);
        expect(vm.songs.length, 1);
      },
    );

    test('rows carry the source-scoped id of the winning copy', () async {
      stubStarred(localServer.id);
      stubStarred('srvA');

      final vm = buildMerged(mode: SongsPageMode.favorites);
      await Future.delayed(Duration.zero);

      expect(vm.songs, isNotEmpty);
      for (final song in vm.songs) {
        expect(
          song.id.startsWith('${localServer.id}:') ||
              song.id.startsWith('srvA:'),
          isTrue,
          reason: 'unscoped song id ${song.id}',
        );
      }
    });
  });
}
