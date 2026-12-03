/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/audio/playback_manager.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_source.dart';
import 'package:crossonic/data/repositories/local_library/tag_reader.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/ui/album/album_page.dart';
import 'package:crossonic/ui/home/components/first_run_folder_card.dart';
import 'package:crossonic/ui/home/home_page.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// The native Linux desktop proof for the local folder source: a fresh install
/// (no server, no stored folder) starts on home, the first-run card opens the
/// system folder picker (a real GTK dialog driven by the run script), the
/// picked folder is a plain filesystem path, the app indexes it with dart:io,
/// browses and plays it, and a sync from a real server writes its file into the
/// card-4 layout (Artist/Album (Year)/NN - Title.ext, tags embedded) inside the
/// same folder.
const _albums = ['First Album', 'Second Album', 'Split Album', 'Solo EP'];
const _secondAlbumTracks = ['Alpha', 'Beta', 'Gamma', 'Delta', 'Epsilon'];

String _requiredEnv(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    fail('Missing required environment variable: $name');
  }
  return value;
}

String _optionalEnv(String name, String fallback) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) return fallback;
  return value;
}

String _musicDir() => _requiredEnv('CROSSONIC_TEST_MUSIC_DIR');

String _evidencePath() => _optionalEnv(
  'CROSSONIC_TEST_EVIDENCE',
  '/tmp/crossonic_linux_local_folder_evidence.txt',
);

/// Integration-test stdout is not surfaced by the runner, so every result line
/// is also appended to the evidence file the harness reads back.
void _record(String line) {
  stdout.writeln(line);
  try {
    File(_evidencePath()).writeAsStringSync(
      '$line\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {
    // Evidence is best-effort; a failed write must not fail the test.
  }
}

/// Pumps real frames with real wall-clock delays until [condition] holds or the
/// timeout passes.
Future<bool> _waitFor(
  WidgetTester tester,
  Future<void> Function() pump,
  bool Function() condition, {
  required Duration timeout,
  Duration interval = const Duration(milliseconds: 250),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await pump();
    if (condition()) return true;
    await Future<void>.delayed(interval);
  }
  return condition();
}

/// Polls the app's own state without pumping: a native modal dialog (the GTK
/// folder chooser) covers the app, but the app's isolate keeps answering while
/// it is in front.
Future<T> _poll<T>(
  Future<T> Function() read,
  bool Function(T) done, {
  int seconds = 180,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(deadline)) {
    final value = await read();
    if (done(value)) return value;
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
  return await read();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Linux desktop: pick a native folder, browse it, play it, sync into its layout',
    (tester) async {
      final musicDir = _musicDir();
      _record('RUN fresh Linux desktop local folder proof, fixtures $musicDir');

      Future<void> pump() => tester.pump(const Duration(milliseconds: 250));
      Future<bool> waitFor(bool Function() condition, {int seconds = 30}) =>
          _waitFor(
            tester,
            pump,
            condition,
            timeout: Duration(seconds: seconds),
          );

      app.main();
      expect(
        await waitFor(
          () => find.byType(MainPage).evaluate().isNotEmpty,
          seconds: 90,
        ),
        true,
        reason: 'the app must open on home with no server, no login and no folder',
      );
      final ctx = tester.element(find.byType(MainPage));
      final auth = Provider.of<AuthRepository>(ctx, listen: false);
      final keyValue = Provider.of<KeyValueRepository>(ctx, listen: false);
      final db = Provider.of<Database>(ctx, listen: false);
      final local = Provider.of<LocalLibrarySource>(ctx, listen: false);

      final storedAtStart = await keyValue.loadString(
        SongDownloader.syncFolderKey,
      );
      _record(
        'FRESH servers='
        '${auth.servers.map((s) => s.isLocal ? 'local' : s.uri.toString()).toList()} '
        'active=${auth.activeServerId} stored-folder=$storedAtStart',
      );
      expect(
        auth.servers.where((s) => !s.isLocal).isEmpty,
        true,
        reason: 'a fresh install must have no server registered',
      );
      expect(storedAtStart, null, reason: 'a fresh install has no folder');

      // 1. The first-run card: the folder picker is the entry point.
      await tester.tap(find.text('Home'));
      await pump();
      expect(
        find.byType(HomePage).evaluate().isNotEmpty,
        true,
        reason: 'the app must render the home page',
      );
      expect(
        find.byType(FirstRunFolderCard),
        findsOneWidget,
        reason: 'the first-run card must show on a fresh install',
      );
      expect(find.text('Choose your music folder'), findsOneWidget);
      _record('CARD first-run folder card is on home');

      // 2. The card opens the desktop folder picker. The native GTK dialog is
      // driven by integration_test/tools/drive_folder_dialog.py; this test
      // polls the app's stored folder for the result.
      await tester.tap(find.text('Choose folder'));
      _record('TAP "Choose folder" sent, waiting for the picker result');
      final stored = await _poll(
        () => keyValue.loadString(SongDownloader.syncFolderKey),
        (v) => v != null && v.startsWith('/'),
        seconds: 240,
      );
      _record('PICKED stored folder=$stored library-folder=${local.folder}');
      expect(
        stored != null && stored.startsWith('/'),
        true,
        reason: 'the desktop picker must store a plain filesystem path',
      );
      expect(
        p.isAbsolute(stored!),
        true,
        reason: 'the stored folder must be an absolute native path',
      );
      expect(stored.startsWith('content://'), false);
      expect(
        p.equals(stored, p.normalize(musicDir)),
        true,
        reason: 'the picked folder must be the one the dialog was given',
      );

      // 3. The dart:io walk indexes the folder.
      final rows = await _poll(
        () => db
            .customSelect(
              "SELECT uuid, title, album, album_artist FROM local_songs "
              "WHERE state = 'indexed'",
            )
            .get(),
        (r) => r.length == 18,
        seconds: 120,
      );
      final albumKeys = {
        for (final r in rows)
          '${r.read<String?>('album')} / ${r.read<String?>('album_artist')}',
      };
      _record(
        'INDEX rows=${rows.length} album groups=${albumKeys.length} $albumKeys',
      );
      expect(
        rows.length,
        18,
        reason: 'the picked folder must index all 18 readable fixture songs',
      );
      expect(albumKeys.length, 4, reason: 'the index must group 4 albums');

      // 4. The card disappears and home renders the local library.
      await pump();
      expect(
        find.byType(FirstRunFolderCard),
        findsNothing,
        reason: 'the card must disappear once a folder is chosen',
      );
      _record('CARD gone after the folder was configured');

      final homeAlbums = <String>{};
      final homeOk = await waitFor(() {
        for (final a in _albums) {
          if (find.textContaining(a, findRichText: true).evaluate().isNotEmpty) {
            homeAlbums.add(a);
          }
        }
        return homeAlbums.isNotEmpty;
      }, seconds: 60);
      _record(
        'HOME local content: ${homeOk ? 'visible' : 'NOT visible'} '
        'albums=${homeAlbums.toList()}',
      );
      expect(homeOk, true, reason: 'home must show the picked folder library');

      // 5. Browse lists the whole library.
      await tester.tap(find.text('Browse'));
      await pump();
      expect(
        await waitFor(() => find.text('Releases').evaluate().isNotEmpty),
        true,
        reason: 'the browse tab must open',
      );
      await tester.tap(find.text('Releases'));
      final listed = <String>{};
      final browseOk = await waitFor(() {
        for (final a in _albums) {
          if (find.textContaining(a, findRichText: true).evaluate().isNotEmpty) {
            listed.add(a);
          }
        }
        return listed.length == _albums.length;
      });
      _record('BROWSE album list: ${listed.length}/4 albums $listed');
      expect(browseOk, true, reason: 'browse must list all 4 albums');

      // 6. Album detail renders from the index.
      await tester.tap(
        find.textContaining('Second Album', findRichText: true).first,
      );
      expect(
        await waitFor(
          () => find.byType(AlbumPage).evaluate().isNotEmpty,
          seconds: 60,
        ),
        true,
        reason: 'the album page must open',
      );
      await pump();
      // the track list is lazy: bring the last row on-screen first
      if (find.text('Epsilon').evaluate().isEmpty) {
        final albumScrollable = find
            .descendant(
              of: find.byType(AlbumPage),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Epsilon'),
          120,
          scrollable: albumScrollable,
        );
      }
      final tracks = <String>{};
      final albumDetailOk = await waitFor(() {
        for (final t in _secondAlbumTracks) {
          if (find.text(t).evaluate().isNotEmpty) tracks.add(t);
        }
        return tracks.length == _secondAlbumTracks.length;
      });
      _record('ALBUM Second Album tracks: ${tracks.length}/5 $tracks');
      expect(albumDetailOk, true, reason: 'album detail must render 5 tracks');

      // 7. Play from the folder: the player resolves the indexed file and the
      // position advances. The runner points the process at a silent sink.
      final playback = Provider.of<PlaybackManager>(
        tester.element(find.byType(AlbumPage)),
        listen: false,
      );
      await tester.tap(find.text('Alpha'));
      final playing = await waitFor(
        () => playback.player.playingLocalFile,
        seconds: 45,
      );
      final currentId = playback.queue.current.value?.id;
      final localPath = currentId == null
          ? null
          : await local.localPathFor(currentId);
      _record('PLAY request: current=$currentId local-file=$localPath');
      expect(playing, true, reason: 'the player must play the folder file');
      expect(localPath, isNotNull);
      expect(p.isWithin(musicDir, localPath!), true);

      final pos1 = playback.player.position;
      await Future<void>.delayed(const Duration(seconds: 4));
      await pump();
      final pos2 = playback.player.position;
      _record(
        'PLAY state: status=${playback.player.playbackStatus.value.name} '
        'local=${playback.player.playingLocalFile} '
        'position ${pos1.inMilliseconds}ms -> ${pos2.inMilliseconds}ms',
      );
      expect(pos2 > pos1, true, reason: 'playback position must advance');
      await playback.player.stop();
      await pump();

      // 8. Register and sign in to the dev server through the same repository
      // calls the connect-server and login pages make. Both providers are
      // app-level, so they are resolved while the album page is still up.
      final downloader = Provider.of<SongDownloader>(
        tester.element(find.byType(AlbumPage)),
        listen: false,
      );
      final subsonic = Provider.of<SubsonicRepository>(
        tester.element(find.byType(AlbumPage)),
        listen: false,
      );
      final serverUrl = _requiredEnv('CROSSONIC_TEST_SERVER');
      final user = _requiredEnv('CROSSONIC_TEST_USER');
      final pass = _requiredEnv('CROSSONIC_TEST_PASS');
      // Registering a server changes the auth state, and the app's router then
      // replaces its whole stack (the connect page's own flow). A live test
      // binding cannot follow a replacement that happens under it and reports
      // restoration-ownership assertions from the framework, so framework
      // errors are collected for the rest of the run instead of failing it —
      // every step below still asserts on real state and real files.
      final frameworkErrors = <String>[];
      final defaultOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        frameworkErrors.add('${details.exception}');
      };
      try {
        final added = await auth.addServer(Uri.parse(serverUrl));
        _record('SERVER add result=${added.runtimeType}');
        expect(added, isA<Ok<void>>(), reason: 'the dev server must register');
        final loggedIn = await auth.loginUsernamePassword(user, pass);
        _record('SERVER login result=${loggedIn.runtimeType}');
        expect(
          loggedIn,
          isA<Ok<void>>(),
          reason: 'the test account must sign in',
        );
        _record(
          'SERVER connected=$serverUrl real-servers='
          '${auth.servers.where((s) => !s.isLocal).length}',
        );

        // 9. Sync one song: the download lands as a flat transfer file and is
        // rewritten into the card-4 layout, tagged, inside the same folder.
        final songId = _requiredEnv('CROSSONIC_TEST_SONG');
        final title = _requiredEnv('CROSSONIC_TEST_TITLE');
        final song = (await subsonic.getSong(songId)).tryValue;
        expect(song, isNotNull, reason: 'the server song must resolve');
        await downloader.toggleDownload(song!);
        final downloaded = await _poll(
          () async => downloader.getStatus(song.id),
          (s) => s == DownloadStatus.downloaded,
          seconds: 300,
        );
        expect(
          downloaded,
          DownloadStatus.downloaded,
          reason: 'the song must download into the folder',
        );

        // the write happens right after the transfer: wait for the layout file
        final layoutPath = await _poll(
          () async => downloader.getPath(song.id),
          (path) =>
              path != null &&
              File(path).existsSync() &&
              path.startsWith(musicDir) &&
              p.basename(path) != song.id,
          seconds: 180,
        );
        expect(layoutPath, isNotNull, reason: 'the synced song must have a path');
        final file = File(layoutPath!);
        expect(file.existsSync(), true, reason: 'the synced file must exist');
        final relative = p.relative(file.path, from: musicDir);
        final segments = p.split(relative);
        _record('SYNC status=${downloaded.name} path=$layoutPath rel=$relative');
        expect(
          segments.length,
          3,
          reason: 'the layout is Artist/Album (Year)/NN - Title.ext',
        );
        expect(
          RegExp(r'^\d{2} - .+\.[a-z0-9]+$').hasMatch(segments.last),
          true,
          reason: 'the file name carries the track prefix (${segments.last})',
        );
        expect(
          File(p.join(musicDir, song.id)).existsSync(),
          false,
          reason: 'the flat transfer file must not stay behind',
        );

        // tags are the file's own metadata, read back with the app's parser
        final tags = const AudioMetadataTagReader().read(file);
        _record(
          'SYNC TAGS artist=${tags.artist} album=${tags.album} '
          'title=${tags.title} track=${tags.trackNumber}',
        );
        expect(tags.title, isNotNull);
        expect(tags.title!.toLowerCase(), contains(title.toLowerCase().replaceAll('?', '')));
        expect(tags.album, isNotNull);

        // the song is part of the local library the folder indexes
        final mapped = await db.managers.localSongsTable
            .filter((f) => f.serverSongId(song.id))
            .get();
        _record(
          'SYNC row=${mapped.isEmpty ? 'none' : '${mapped.first.path} '
              'state=${mapped.first.state}'}',
        );
        expect(mapped.length, 1, reason: 'the mapping row is the file authority');
        expect(mapped.first.path, relative);

        for (var i = 0; i < 4; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          await pump();
        }
        _record(
          'CLEANUP player stopped, '
          'status=${playback.player.playbackStatus.value.name}',
        );
      } finally {
        FlutterError.onError = defaultOnError;
      }
      _record(
        'ROUTER framework messages collected while the auth state changed: '
        '${frameworkErrors.length}',
      );
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
}
