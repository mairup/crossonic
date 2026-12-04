import 'dart:async';

import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/song/song_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

Song makeSong(String id, {String? albumId}) => Song(
  id: id,
  coverId: 'cover-$id',
  title: 'Song $id',
  displayArtist: 'Artist',
  artists: const [],
  album: albumId == null ? null : (id: albumId, name: 'Album'),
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

Album makeAlbum(String id, List<Song> songs) => Album(
  id: id,
  name: 'Album',
  coverId: 'cover',
  releaseDate: null,
  originalDate: null,
  songs: songs,
  songCount: songs.length,
  displayArtist: 'Artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  version: null,
  musicBrainzId: null,
);

void main() {
  late MockSubsonicRepository subsonic;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;

  setUpAll(() {
    registerFallbackValue(const <Song>[]);
  });

  setUp(() {
    subsonic = MockSubsonicRepository();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();

    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => player.playOnNextMediaChange()).thenReturn(null);
    when(() => queue.replace(any(), any())).thenAnswer((_) async {});
  });

  SongViewModel buildViewModel() =>
      SongViewModel(subsonicRepository: subsonic, playbackManager: playback);

  test('missing song fails without touching the queue', () async {
    when(() => subsonic.getSong(any()))
        .thenAnswer((_) async => Result.error(Exception('gone')));

    final viewModel = buildViewModel();
    await viewModel.load('1/2');

    expect(viewModel.status, FetchStatus.failure);
    expect(viewModel.albumId, isNull);
    verifyNever(() => player.playOnNextMediaChange());
    verifyNever(() => queue.replace(any(), any()));
  });

  test('song without an album fails', () async {
    when(() => subsonic.getSong(any()))
        .thenAnswer((_) async => Result.ok(makeSong('1/2')));

    final viewModel = buildViewModel();
    await viewModel.load('1/2');

    expect(viewModel.status, FetchStatus.failure);
    verifyNever(() => queue.replace(any(), any()));
  });

  test('album fetch failure fails without touching the queue', () async {
    when(() => subsonic.getSong('1/2'))
        .thenAnswer((_) async => Result.ok(makeSong('1/2', albumId: 'a1')));
    when(() => subsonic.getAlbum('a1'))
        .thenAnswer((_) async => Result.error(Exception('gone')));

    final viewModel = buildViewModel();
    await viewModel.load('1/2');

    expect(viewModel.status, FetchStatus.failure);
    verifyNever(() => queue.replace(any(), any()));
  });

  test(
    'song resolves to its album and queues the album at the shared track',
    () async {
      when(() => subsonic.getSong('1/2'))
          .thenAnswer((_) async => Result.ok(makeSong('1/2', albumId: 'a1')));
      when(() => subsonic.getAlbum('a1')).thenAnswer(
        (_) async =>
            Result.ok(makeAlbum('a1', [makeSong('1/1'), makeSong('1/2')])),
      );

      final viewModel = buildViewModel();
      await viewModel.load('1/2');

      expect(viewModel.status, FetchStatus.success);
      expect(viewModel.albumId, 'a1');
      // the queue is readied, not started: a share link never autoplays
      verifyNever(() => player.playOnNextMediaChange());
      verify(
        () => queue.replace(
          any(that: predicate((songs) => (songs as List).length == 2)),
          1,
        ),
      ).called(1);
    },
  );

  test('song not on its album fails without touching the queue', () async {
    when(() => subsonic.getSong('1/2'))
        .thenAnswer((_) async => Result.ok(makeSong('1/2', albumId: 'a1')));
    when(() => subsonic.getAlbum('a1'))
        .thenAnswer((_) async => Result.ok(makeAlbum('a1', [makeSong('1/1')])));

    final viewModel = buildViewModel();
    await viewModel.load('1/2');

    expect(viewModel.status, FetchStatus.failure);
    verifyNever(() => queue.replace(any(), any()));
  });

  test('disposing mid-load does not notify a dead notifier', () async {
    // the SongPage disposes its view model when the user backs out or when
    // the stack is rebuilt under it; the in-flight fetch must then finish
    // without writing to a disposed ChangeNotifier
    final songCompleter = Completer<Result<Song>>();
    when(() => subsonic.getSong('1/2')).thenAnswer((_) => songCompleter.future);
    when(() => subsonic.getAlbum('a1')).thenAnswer(
      (_) async =>
          Result.ok(makeAlbum('a1', [makeSong('1/2', albumId: 'a1')])),
    );

    final viewModel = buildViewModel();
    final load = viewModel.load('1/2');
    viewModel.dispose();
    songCompleter.complete(Result.ok(makeSong('1/2', albumId: 'a1')));

    await load;

    expect(viewModel.status, FetchStatus.success);
    expect(viewModel.albumId, 'a1');
  });
  test(
    'the raw share id matches the album song by its resolved id',
    () async {
      // a share link carries the server's raw id, while the album lists the
      // repository's namespaced ids: the track is found through the id the
      // repository resolved for the fetched song, not the requested one
      when(() => subsonic.getSong('1/2')).thenAnswer(
        (_) async => Result.ok(makeSong('srv:1/2', albumId: 'a1')),
      );
      when(() => subsonic.getAlbum('a1')).thenAnswer(
        (_) async => Result.ok(
          makeAlbum('a1', [
            makeSong('srv:1/1', albumId: 'a1'),
            makeSong('srv:1/2', albumId: 'a1'),
            makeSong('srv:1/3', albumId: 'a1'),
          ]),
        ),
      );

      final viewModel = buildViewModel();
      await viewModel.load('1/2');

      expect(viewModel.status, FetchStatus.success);
      expect(viewModel.albumId, 'a1');
      verify(() => queue.replace(any(), 1)).called(1);
    },
  );

}
