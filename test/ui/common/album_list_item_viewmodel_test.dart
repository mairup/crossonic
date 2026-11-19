import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/audio/player_manager.dart';
import 'package:crossonic/data/repositories/audio/queue/queue_manager.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/common/album_list_item_viewmodel.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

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

Album makeAlbum({String id = 'album-1'}) => Album(
      id: id,
      name: 'Album',
      coverId: 'cover',
      releaseDate: null,
      originalDate: null,
      songs: const [],
      songCount: 0,
      displayArtist: 'Artist',
      artists: const [],
      discTitles: const {},
      releaseType: ReleaseType.album,
      version: null,
      musicBrainzId: null,
    );

void main() {
  setUpAll(() {
    registerFallbackValue(FavoriteType.album);
    registerFallbackValue(SyncCollectionType.album);
    registerFallbackValue(const <Song>[]);
    registerFallbackValue(makeAlbum());
  });

  late MockSubsonicRepository subsonic;
  late MockFavoritesRepository favorites;
  late MockPlaybackManager playback;
  late MockPlayerManager player;
  late MockQueueManager queue;
  late MockSongDownloader downloader;

  setUp(() {
    subsonic = MockSubsonicRepository();
    favorites = MockFavoritesRepository();
    playback = MockPlaybackManager();
    player = MockPlayerManager();
    queue = MockQueueManager();
    downloader = MockSongDownloader();

    when(() => playback.player).thenReturn(player);
    when(() => playback.queue).thenReturn(queue);
    when(() => player.playOnNextMediaChange()).thenReturn(null);
    when(() => queue.replace(any(), any())).thenAnswer((_) async {});
    when(() => queue.addAll(any(), any())).thenAnswer((_) async {});
    when(() => favorites.isFavorite(any(), any())).thenReturn(false);

    // the sync entry is gated on the downloader, which owns the collection
    // record; the default mock is a native platform with nothing synced
    when(() => downloader.localSyncSupported).thenReturn(true);
    when(() => downloader.isCollectionSynced(any(), any())).thenReturn(false);
    when(() => downloader.addListener(any())).thenReturn(null);
    when(() => downloader.removeListener(any())).thenReturn(null);
    when(() => downloader.setCollectionSync(any(), any()))
        .thenAnswer((_) async => const Result.ok(null));
  });

  AlbumListItemViewModel buildViewModel({Album? album}) =>
      AlbumListItemViewModel(
        favoritesRepository: favorites,
        playbackManager: playback,
        subsonicRepository: subsonic,
        songDownloader: downloader,
        album: album ?? makeAlbum(),
      );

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
      verify(() => favorites.setFavorite(FavoriteType.album, 'album-1', true))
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

  test('reflects the repository favorite state at construction', () {
    when(() => favorites.isFavorite(FavoriteType.album, 'album-1'))
        .thenReturn(true);

    final vm = buildViewModel();

    expect(vm.favorite, isTrue);
  });

  test('reflects external favorite changes from the repository', () {
    final vm = buildViewModel();
    final listener =
        verify(() => favorites.addListener(captureAny())).captured.single
            as void Function();
    expect(vm.favorite, isFalse);

    when(() => favorites.isFavorite(FavoriteType.album, 'album-1'))
        .thenReturn(true);
    listener();

    expect(vm.favorite, isTrue);
  });

  test('stops listening to the repository after dispose', () {
    final vm = buildViewModel();

    vm.dispose();

    verify(() => favorites.removeListener(any())).called(1);
    verify(() => downloader.removeListener(any())).called(1);
  });

  group('sync', () {
    test('reads the sync state from the downloader', () {
      when(() => downloader.isCollectionSynced(any(), any())).thenReturn(true);

      final vm = buildViewModel();

      expect(vm.syncSupported, isTrue);
      expect(vm.synced, isTrue);
    });

    test('a browser reports no sync support', () {
      when(() => downloader.localSyncSupported).thenReturn(false);

      final vm = buildViewModel();

      expect(vm.syncSupported, isFalse);
    });

    test('enabling fetches the album songs and records the collection',
        () async {
      final songs = [makeSong('a'), makeSong('b')];
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.ok(songs));
      final vm = buildViewModel();

      final result = await vm.toggleSync();

      expect(result, isA<Ok>());
      verify(() => subsonic.getAlbumSongs(any())).called(1);
      final recorded = verify(
        () => downloader.setCollectionSync(captureAny(), captureAny()),
      ).captured;
      expect(recorded, [SyncCollectionType.album, 'album-1']);
    });

    test('removing the collection does not fetch songs', () async {
      when(() => downloader.isCollectionSynced(any(), any())).thenReturn(true);
      final vm = buildViewModel();

      final result = await vm.toggleSync();

      expect(result, isA<Ok>());
      verifyNever(() => subsonic.getAlbumSongs(any()));
      verify(() => downloader.setCollectionSync(any(), any())).called(1);
    });

    test('a collection whose songs cannot be fetched is not added', () async {
      final failure = Exception('server offline');
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.error(failure));
      final vm = buildViewModel();

      final result = await vm.toggleSync();

      expect((result as Err).error, same(failure));
      verifyNever(() => downloader.setCollectionSync(any(), any()));
    });

    test('a downloader change reaches the listeners', () {
      final vm = buildViewModel();
      final listener =
          verify(() => downloader.addListener(captureAny())).captured.single
              as void Function();
      var notified = false;
      vm.addListener(() => notified = true);

      when(() => downloader.isCollectionSynced(any(), any())).thenReturn(true);
      listener();

      expect(vm.synced, isTrue);
      expect(notified, isTrue);
    });
  });

  group('play', () {
    test('replaces the queue with the album songs', () async {
      final songs = [makeSong('a'), makeSong('b')];
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.ok(songs));
      final vm = buildViewModel();

      final result = await vm.play();

      expect(result, isA<Ok>());
      verify(() => player.playOnNextMediaChange()).called(1);
      verify(() => queue.replace(songs, 0)).called(1);
    });

    test('shuffles the album songs in place before replacing the queue',
        () async {
      final songs = [makeSong('a'), makeSong('b')];
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.ok(songs));
      final vm = buildViewModel();

      final result = await vm.play(shuffle: true);

      expect(result, isA<Ok>());
      verify(() => player.playOnNextMediaChange()).called(1);
      verify(() => queue.replace(songs, 0)).called(1);
    });

    test('propagates the error and does not touch the queue', () async {
      final failure = Exception('nope');
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.error(failure));
      final vm = buildViewModel();

      final result = await vm.play();

      expect((result as Err).error, same(failure));
      verifyNever(() => player.playOnNextMediaChange());
      verifyNever(() => queue.replace(any(), any()));
    });
  });

  group('addToQueue', () {
    test('appends the album songs to the queue', () async {
      final songs = [makeSong('a'), makeSong('b')];
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.ok(songs));
      final vm = buildViewModel();

      final result = await vm.addToQueue(true);

      expect(result, isA<Ok>());
      verify(() => queue.addAll(songs, true)).called(1);
    });

    test('propagates the error and does not enqueue', () async {
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.error(Exception('nope')));
      final vm = buildViewModel();

      final result = await vm.addToQueue(false);

      expect(result, isA<Err>());
      verifyNever(() => queue.addAll(any(), any()));
    });
  });

  group('getSongs', () {
    test('returns the album songs from the repository', () async {
      final songs = [makeSong('a'), makeSong('b')];
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.ok(songs));
      final vm = buildViewModel();

      final result = await vm.getSongs();

      expect(result, isA<Ok>());
      expect((result as Ok).value, songs);
    });

    test('propagates the error', () async {
      final failure = Exception('nope');
      when(() => subsonic.getAlbumSongs(any()))
          .thenAnswer((_) async => Result.error(failure));
      final vm = buildViewModel();

      final result = await vm.getSongs();

      expect((result as Err).error, same(failure));
    });
  });
}