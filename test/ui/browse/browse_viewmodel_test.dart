/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/subsonic/models/album.dart';
import 'package:crossonic/data/repositories/subsonic/models/artist.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/ui/browse/browse_viewmodel.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/fetch_status.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockMusicFoldersRepository extends Mock
    implements MusicFoldersRepository {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockLocalLibrarySource extends Mock implements LocalLibrarySource {}

Song _song(String id, String title) => Song(
  id: id,
  coverId: id,
  title: title,
  displayArtist: 'Artist',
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
  late MockSubsonicRepository subsonic;
  late MockMusicFoldersRepository musicFolders;
  late MockAuthRepository auth;
  late MockLocalLibrarySource localLibrary;
  late StreamController<Set<int>> folderStream;

  setUp(() {
    subsonic = MockSubsonicRepository();
    musicFolders = MockMusicFoldersRepository();
    auth = MockAuthRepository();
    localLibrary = MockLocalLibrarySource();
    folderStream = StreamController<Set<int>>.broadcast();

    when(() => musicFolders.debounced).thenAnswer((_) => folderStream.stream);
    when(() => auth.activeServerId).thenReturn('srv1');
    when(() => localLibrary.hasFolder).thenReturn(true);
  });

  tearDown(() async {
    await folderStream.close();
  });

  test('searches server and local concurrently and keeps both grouped', () async {
    when(
      () => subsonic.search(
        'alpha',
        artistCount: 3,
        albumCount: 5,
        songCount: 15,
      ),
    ).thenAnswer(
      (_) async => Result.ok((
        songs: [_song('srv1:s1', 'Alpha Server')],
        albums: const <Album>[],
        artists: const <Artist>[],
      )),
    );
    when(
      () => subsonic.search(
        'alpha',
        artistCount: 3,
        albumCount: 5,
        songCount: 15,
        serverId: AuthRepository.localServerId,
      ),
    ).thenAnswer(
      (_) async => Result.ok((
        songs: [_song('local:u1', 'Alpha Local')],
        albums: const <Album>[],
        artists: const <Artist>[],
      )),
    );

    final vm = BrowseViewModel(
      subsonicRepository: subsonic,
      musicFolders: musicFolders,
      authRepository: auth,
      localLibrary: localLibrary,
    );
    await vm.updateSearchText('alpha');

    expect(vm.searchStatus, FetchStatus.success);
    expect(vm.hasServerResults, isTrue);
    expect(vm.hasLocalResults, isTrue);
    expect(vm.songs.map((s) => s.title), ['Alpha Server']);
    expect(vm.localSongs.map((s) => s.title), ['Alpha Local']);
    vm.dispose();
  });

  test('still shows local results when server search fails', () async {
    when(
      () => subsonic.search(
        'alpha',
        artistCount: 3,
        albumCount: 5,
        songCount: 15,
      ),
    ).thenAnswer((_) async => Result.error(ConnectionException()));
    when(
      () => subsonic.search(
        'alpha',
        artistCount: 3,
        albumCount: 5,
        songCount: 15,
        serverId: AuthRepository.localServerId,
      ),
    ).thenAnswer(
      (_) async => Result.ok((
        songs: [_song('local:u1', 'Alpha Local')],
        albums: const <Album>[],
        artists: const <Artist>[],
      )),
    );

    final vm = BrowseViewModel(
      subsonicRepository: subsonic,
      musicFolders: musicFolders,
      authRepository: auth,
      localLibrary: localLibrary,
    );
    await vm.updateSearchText('alpha');

    expect(vm.searchStatus, FetchStatus.success);
    expect(vm.hasServerResults, isFalse);
    expect(vm.hasLocalResults, isTrue);
    expect(vm.localSongs.map((s) => s.title), ['Alpha Local']);
    vm.dispose();
  });
}
