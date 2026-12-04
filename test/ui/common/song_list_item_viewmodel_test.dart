import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/ui/common/song_list_item_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rxdart/rxdart.dart';

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

class MockPlaybackManager extends Mock implements PlaybackManager {}

class MockPlayerManager extends Mock implements PlayerManager {}

class MockQueueManager extends Mock implements QueueManager {}

class MockSongDownloader extends Mock implements SongDownloader {}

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
    registerFallbackValue(FavoriteType.song);
    registerFallbackValue(makeSong('fallback'));
    registerFallbackValue(const <Song>[]);
  });

  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockSongDownloader downloader;
  late BehaviorSubject<Song?> current;
  late BehaviorSubject<PlaybackStatus> status;

  setUp(() {
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    downloader = MockSongDownloader();
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.getStatus(any())).thenReturn(DownloadStatus.none);
    current = BehaviorSubject<Song?>.seeded(null);
    status = BehaviorSubject<PlaybackStatus>.seeded(PlaybackStatus.stopped);

    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => queue.current).thenAnswer((_) => current.stream);
    when(() => player.playbackStatus).thenAnswer((_) => status.stream);
    when(() => player.playOnNextMediaChange()).thenReturn(null);
    when(() => player.play()).thenAnswer((_) async {});
    when(() => player.pause()).thenAnswer((_) async {});
    when(() => queue.replace(any(), any())).thenAnswer((_) async {});
    when(() => queue.add(any(), any())).thenAnswer((_) async {});
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);
  });

  tearDown(() async {
    await current.close();
    await status.close();
  });

  SongListItemViewModel buildViewModel({
    Song? song,
    bool disablePlaybackStatus = false,
  }) =>
      SongListItemViewModel(
        favoritesRepository: favorites,
        playbackManager: playback,
        song: song ?? makeSong('a'),
        disablePlaybackStatus: disablePlaybackStatus,
      );

  Future<void> pump() => Future.delayed(Duration.zero);

  group('playbackStatus', () {
    test('is null while the song is not the current one', () {
      final vm = buildViewModel();
      expect(vm.playbackStatus, isNull);
    });

    test('reflects the player status once the song becomes current', () async {
      final vm = buildViewModel();
      var notifications = 0;
      vm.addListener(() => notifications++);

      current.add(makeSong('a'));
      status.add(PlaybackStatus.playing);
      await pump();

      expect(vm.playbackStatus, PlaybackStatus.playing);
      expect(notifications, greaterThan(0),
          reason: 'listeners notified when the song became current');
    });

    test('returns to null when a different song becomes current', () async {
      final vm = buildViewModel();
      current.add(makeSong('a'));
      status.add(PlaybackStatus.playing);
      await pump();
      expect(vm.playbackStatus, PlaybackStatus.playing);

      current.add(makeSong('b'));
      await pump();

      expect(vm.playbackStatus, isNull);
    });

    test('reflects an already-current song at construction', () {
      current.add(makeSong('a'));
      status.add(PlaybackStatus.playing);

      final vm = buildViewModel();

      expect(vm.playbackStatus, PlaybackStatus.playing);
    });

    test('never tracks status when playback status is disabled', () async {
      final vm = buildViewModel(disablePlaybackStatus: true);

      current.add(makeSong('a'));
      status.add(PlaybackStatus.playing);
      await pump();

      expect(vm.playbackStatus, isNull);
      verifyNever(() => queue.current);
    });
  });

  group('toggleFavorite', () {
    test('optimistically marks favorite and persists', () async {
      when(() => favorites.setFavorite(any(), any(), any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();
      var notified = false;
      vm.addListener(() => notified = true);

      final result = await vm.toggleFavorite();

      expect(result, isA<Ok>());
      expect(vm.favorite, isTrue);
      expect(notified, isTrue);
      verify(() => favorites.setFavorite(FavoriteType.song, 'a', true))
          .called(1);
    });

    test('unfavorites and persists false when already favorite', () async {
      when(() => favorites.isFavorite(FavoriteType.song, 'a')).thenReturn(true);
      when(() => favorites.setFavorite(any(), any(), any()))
          .thenAnswer((_) async => const Result.ok(null));
      final vm = buildViewModel();
      expect(vm.favorite, isTrue);

      final result = await vm.toggleFavorite();

      expect(result, isA<Ok>());
      expect(vm.favorite, isFalse);
      verify(() => favorites.setFavorite(FavoriteType.song, 'a', false))
          .called(1);
    });

    test('rolls back when persisting fails', () async {
      when(() => favorites.setFavorite(any(), any(), any()))
          .thenAnswer((_) async => Result.error(Exception('offline')));
      final vm = buildViewModel();

      final seen = <bool>[];
      vm.addListener(() => seen.add(vm.favorite));

      final result = await vm.toggleFavorite();

      expect(result, isA<Err>());
      expect(vm.favorite, isFalse);
      expect(seen, [true, false],
          reason: 'listeners notified of the optimistic change then rollback');
    });
  });

  test('reflects external favorite changes from the repository', () {
    final vm = buildViewModel();
    final listener =
        verify(() => favorites.addListener(captureAny())).captured.first
            as void Function();
    expect(vm.favorite, isFalse);
    var notified = false;
    vm.addListener(() => notified = true);

    when(() => favorites.isFavorite(FavoriteType.song, 'a')).thenReturn(true);
    listener();

    expect(vm.favorite, isTrue);
    expect(notified, isTrue);
  });

  test('dispose stops reacting to external favorite changes', () {
    final vm = buildViewModel();
    final listener =
        verify(() => favorites.addListener(captureAny())).captured.first
            as void Function();

    vm.dispose();
    verify(() => favorites.removeListener(listener)).called(1);
  });

  group('playback actions', () {
    test('playSong arms play-on-change and replaces the queue', () async {
      final song = makeSong('a');
      final vm = buildViewModel(song: song);

      await vm.playSong();

      verify(() => player.playOnNextMediaChange()).called(1);
      verify(() => queue.replace([song])).called(1);
    });

    test('play and pause delegate to the player', () async {
      final vm = buildViewModel();

      await vm.play();
      await vm.pause();

      verify(() => player.play()).called(1);
      verify(() => player.pause()).called(1);
    });

    test('addToQueue adds the song with the given priority', () {
      final song = makeSong('a');
      final vm = buildViewModel(song: song);

      vm.addToQueue(true);

      verify(() => queue.add(song, true)).called(1);
    });
  });

  group('offline download status', () {
    /// A downloader mock that records the listener the view model registers,
    /// so a test can fire a status change the way the real downloader does.
    /// [status] is the live download status the mock reports.
    (MockSongDownloader, void Function()) buildDownloader(
      DownloadStatus Function() status,
    ) {
      final downloader = MockSongDownloader();
      void Function()? registered;
      when(() => downloader.addListener(any())).thenAnswer((i) {
        registered = i.positionalArguments[0] as void Function();
      });
      when(() => downloader.removeListener(any())).thenReturn(null);
      when(() => downloader.getStatus(any())).thenAnswer((_) => status());
      return (
        downloader,
        () => registered!(),
      );
    }

    test('removing an enqueued download is not reported as a failure', () async {
      var status = DownloadStatus.none;
      final (downloader, fire) = buildDownloader(() => status);
      // the toggle is symmetric: the second call models removing the download
      when(() => downloader.toggleDownload(any())).thenAnswer((_) async {
        status = status == DownloadStatus.none
            ? DownloadStatus.enqueued
            : DownloadStatus.none;
        return const Result.ok(null);
      });

      final vm = SongListItemViewModel(
        favoritesRepository: favorites,
        playbackManager: playback,
        song: makeSong('dl1'),
        downloader: downloader,
      );
      addTearDown(vm.dispose);

      await vm.toggleDownload();
      expect(vm.downloadStatus, DownloadStatus.enqueued);
      await vm.toggleDownload();
      expect(vm.downloadStatus, DownloadStatus.none);
      // the removal cleared the status; that is a user action, not a failure
      fire();
      expect(vm.consumeDownloadFailure(), isFalse);
    });

    test('a download that vanishes without a file is reported as a failure',
        () async {
      var status = DownloadStatus.none;
      final (downloader, fire) = buildDownloader(() => status);
      when(() => downloader.toggleDownload(any())).thenAnswer((_) async {
        status = DownloadStatus.enqueued;
        return const Result.ok(null);
      });

      final vm = SongListItemViewModel(
        favoritesRepository: favorites,
        playbackManager: playback,
        song: makeSong('dl2'),
        downloader: downloader,
      );
      addTearDown(vm.dispose);

      await vm.toggleDownload();
      expect(vm.downloadStatus, DownloadStatus.enqueued);
      // the transcode failed on the server: status clears with no file
      status = DownloadStatus.none;
      fire();
      expect(vm.consumeDownloadFailure(), isTrue);
    });
  });

  group('sync members', () {
    SongListItemViewModel buildWithDownloader({Song? song}) =>
        SongListItemViewModel(
          favoritesRepository: favorites,
          playbackManager: playback,
          song: song ?? makeSong('a'),
          downloader: downloader,
        );

    test('syncSupported mirrors the downloader platform gate', () {
      when(() => downloader.localSyncSupported).thenReturn(false);
      final vm = buildWithDownloader();

      expect(vm.syncSupported, isFalse);
      vm.dispose();
    });

    test("synced follows the song's file status", () {
      when(() => downloader.getStatus('a'))
          .thenReturn(DownloadStatus.downloaded);
      final vm = buildWithDownloader();

      expect(vm.synced, isTrue);
      vm.dispose();
    });

    test('a status change reaching the downloader notifies the row', () {
      final vm = buildWithDownloader();
      expect(vm.synced, isFalse);

      var notified = false;
      vm.addListener(() => notified = true);

      // the downloader reports the file landed: same listener the downloader
      // calls on every status change
      when(() => downloader.getStatus('a'))
          .thenReturn(DownloadStatus.downloaded);
      final listener = verify(
        () => downloader.addListener(captureAny()),
      ).captured.single as void Function();
      listener();

      expect(notified, isTrue);
      expect(vm.synced, isTrue);
      vm.dispose();
    });

    test('an unchanged status does not notify again', () {
      final vm = buildWithDownloader();
      var notified = 0;
      vm.addListener(() => notified++);
      final listener = verify(
        () => downloader.addListener(captureAny()),
      ).captured.single as void Function();

      listener();

      expect(notified, 0);
      vm.dispose();
    });
  });

}
