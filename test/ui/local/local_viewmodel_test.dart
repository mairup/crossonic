/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/local/local_viewmodel.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

Album _album(String id, String name) => Album(
  id: id,
  coverId: id,
  name: name,
  displayArtist: 'Local Artist',
  artists: const [],
  discTitles: const {},
  releaseType: ReleaseType.album,
  songCount: 1,
  releaseDate: null,
  originalDate: null,
  version: null,
  musicBrainzId: null,
  songs: null,
);

Artist _artist(String id, String name) => Artist(
  id: id,
  coverId: id,
  name: name,
  albumCount: 1,
  genres: null,
  albums: null,
);

Song _song(String id, String title) => Song(
  id: id,
  coverId: id,
  title: title,
  displayArtist: 'Local Artist',
  artists: const [],
  album: null,
  genres: const [],
  duration: const Duration(seconds: 120),
  bpm: null,
  trackNr: 1,
  discNr: 1,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: null,
  contentType: 'audio/mpeg',
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
  suffix: 'mp3',
);

void main() {
  late MockLocalLibrarySource library;
  late MockSubsonicRepository subsonic;

  setUpAll(() {
    registerFallbackValue(AlbumsSortMode.recentlyAdded);
  });

  setUp(() {
    library = MockLocalLibrarySource();
    subsonic = MockSubsonicRepository();
    when(() => library.hasFolder).thenReturn(false);
    when(() => library.scanning).thenReturn(false);
    when(() => library.folderDisplay).thenReturn('/Music');
    when(() => library.addListener(any())).thenReturn(null);
    when(() => library.removeListener(any())).thenReturn(null);
  });

  test('stays empty without querying when no local folder is set', () async {
    when(() => library.hasFolder).thenReturn(false);

    final vm = LocalViewModel(
      localLibrary: library,
      subsonicRepository: subsonic,
    );
    await Future<void>.delayed(Duration.zero);

    expect(vm.hasFolder, isFalse);
    expect(vm.isEmpty, isTrue);
    expect(vm.status, FetchStatus.success);
    verifyNever(
      () => subsonic.getAlbums(any(), any(), any(), any(), any()),
    );
    vm.dispose();
  });

  test('loads local albums, artists, and songs scoped to local server', () async {
    when(() => library.hasFolder).thenReturn(true);
    when(
      () => subsonic.getAlbums(
        AlbumsSortMode.recentlyAdded,
        20,
        0,
        null,
        AuthRepository.localServerId,
      ),
    ).thenAnswer((_) async => Result.ok([_album('local:al1', 'My Album')]));
    when(
      () => subsonic.getArtists(serverId: AuthRepository.localServerId),
    ).thenAnswer((_) async => Result.ok([_artist('local:ar1', 'My Artist')]));
    when(
      () => subsonic.getRandomSongs(
        count: 15,
        serverId: AuthRepository.localServerId,
      ),
    ).thenAnswer((_) async => Result.ok([_song('local:s1', 'My Track')]));

    final vm = LocalViewModel(
      localLibrary: library,
      subsonicRepository: subsonic,
    );
    await Future<void>.delayed(Duration.zero);

    expect(vm.status, FetchStatus.success);
    expect(vm.recentAlbums.map((a) => a.name), ['My Album']);
    expect(vm.artists.map((a) => a.name), ['My Artist']);
    expect(vm.songs.map((s) => s.title), ['My Track']);
    vm.dispose();
  });

  test('refresh scans local library then reloads', () async {
    when(() => library.hasFolder).thenReturn(true);
    when(() => library.scan()).thenAnswer((_) async => const ScanReport());
    when(
      () => subsonic.getAlbums(
        AlbumsSortMode.recentlyAdded,
        20,
        0,
        null,
        AuthRepository.localServerId,
      ),
    ).thenAnswer((_) async => const Result.ok([]));
    when(
      () => subsonic.getArtists(serverId: AuthRepository.localServerId),
    ).thenAnswer((_) async => const Result.ok([]));
    when(
      () => subsonic.getRandomSongs(
        count: 15,
        serverId: AuthRepository.localServerId,
      ),
    ).thenAnswer((_) async => const Result.ok([]));

    final vm = LocalViewModel(
      localLibrary: library,
      subsonicRepository: subsonic,
    );
    await Future<void>.delayed(Duration.zero);
    await vm.refresh();

    verify(() => library.scan()).called(1);
    vm.dispose();
  });
}
