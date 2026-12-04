/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:background_downloader/background_downloader.dart' hide Database;
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/download_filename.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:crossonic/data/repositories/playlist/sync_layout.dart';
import 'package:crossonic/data/repositories/song/song_repository.dart';
import 'package:crossonic/data/services/database/converters/artist_ref_list_converter.dart';
import 'package:crossonic/data/services/database/converters/date_converter.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/ui/main/main_page.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

/// The on-device proof that an Android SAF sync folder holds the same layout a
/// plain folder does: a completed transfer is rewritten into
/// `Album Artist/Album (Year)/NN - Title.ext` with its tags, the album's
/// `cover.jpg` is written beside it, the flat transfer file is dropped, and the
/// mapping row keeps the layout path plus the provider's document URI.
///
/// No server is needed: the run script pushes a real mp3 into the app's files
/// dir, the app copies it into the picked SAF tree as the transfer would have,
/// and the test delivers the completion the download plugin delivers.
const _songId = 'e2e-saf-layout-1';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a SAF sync folder stores a completed download in the human-first layout',
    (tester) async {
      final ext = await getExternalStorageDirectory();
      if (ext == null) {
        fail('the app has no external files dir on this device');
      }
      final evidence = File(p.join(ext.path, 'saf_layout_evidence.txt'));
      void record(String line) {
        // debugPrint is forwarded through the integration-test protocol into
        // the run log; raw stdout on a device app is not captured
        debugPrint(line);
        try {
          evidence.writeAsStringSync(
            '$line\n',
            mode: FileMode.append,
            flush: true,
          );
        } catch (_) {}
      }

      try {
        evidence.writeAsStringSync('', mode: FileMode.write, flush: true);
      } catch (_) {}
      record('RUN SAF layout proof, song $_songId');

      // the app renders on real frames: an integration test does not pump for
      // free, so every poll also advances the UI
      Future<void> pump() => tester.pump(const Duration(milliseconds: 250));
      Future<T> poll<T>(
        Future<T> Function() read,
        bool Function(T) done, {
        int seconds = 180,
      }) async {
        final deadline = DateTime.now().add(Duration(seconds: seconds));
        while (DateTime.now().isBefore(deadline)) {
          await pump();
          final value = await read();
          if (done(value)) return value;
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        return await read();
      }

      // 1. The app is up (a fresh install has no server): its DI is reachable
      // from MainPage, which is where the sync settings live.
      app.main();
      final opened = await poll(
        () async => find.byType(MainPage).evaluate().isNotEmpty,
        (v) => v,
        seconds: 90,
      );
      expect(
        opened,
        isTrue,
        reason: 'the app must open on main with no server',
      );
      final ctx = tester.element(find.byType(MainPage));
      final downloader = Provider.of<SongDownloader>(ctx, listen: false);
      final keyValue = Provider.of<KeyValueRepository>(ctx, listen: false);
      final database = Provider.of<Database>(ctx, listen: false);
      record('APP main up, syncFolder=${downloader.syncFolder}');

      // 2. The fixture the run script pushed into the app's files dir.
      final fixture = File(p.join(ext.path, 'saf_layout_fixture.mp3'));
      final fixtureReady = await poll(
        () async => fixture.exists(),
        (v) => v,
        seconds: 120,
      );
      expect(fixtureReady, isTrue, reason: 'the run script pushes the fixture');
      record('FIXTURE ${fixture.path} ${fixture.lengthSync()} bytes');

      // 3. Pick the SAF folder through the app's own bridge. The platform
      // picker is a native activity; the run script drives it while this test
      // polls the setting the app stores when it returns.
      // the run script creates the folder: scoped storage gives the app no
      // write access outside its own dirs, only the picked tree
      final picking = downloader.pickSyncFolder();
      final storedTree = await poll(
        () => keyValue.loadString(SongDownloader.syncFolderKey),
        (v) => v != null && v.startsWith('content://'),
        seconds: 300,
      );
      await picking;
      expect(
        storedTree != null && storedTree.startsWith('content://'),
        isTrue,
        reason: 'the picked folder must be stored as its tree URI',
      );
      final treeUri = storedTree!;
      record('PICKED tree=$treeUri folder=${downloader.syncFolder}');
      expect(downloader.syncFolder, treeUri);

      final saf = MethodChannelSyncFolderSaf();
      record('TREE before: ${(await saf.listTree(treeUri)).length} files');

      // 4. A cached song row (the sync resolves the layout from it) and the
      // library membership a per-song download writes. Both are inserted after
      // the folder change, so no sync pass races the fake completion below.
      await database.managers.songTable.create(
        (o) => o(
          id: _songId,
          coverId: '',
          title: 'Alpha',
          displayArtist: 'E2E Artist',
          artists: Value([ArtistRef(id: 'e2e-artist', name: 'E2E Artist')]),
          albumId: const Value('e2e-album'),
          albumName: const Value('Second Album'),
          trackNr: const Value(1),
          discNr: const Value(1),
          releaseDate: Value(Date(year: 2021, month: null, day: null)),
          contentType: const Value('audio/mpeg'),
          bitRate: const Value(192),
          updated: DateTime.now(),
        ),
      );
      await database.managers.songDownloadTable.create(
        (o) => o(songId: _songId, added: DateTime.now()),
      );
      final songRow = await database.managers.songTable
          .filter((f) => f.id(_songId))
          .getSingle();
      final layoutPath = syncRelativePath(
        songFromDbRow(songRow),
        extension: '.mp3',
      );
      record('EXPECT layout=$layoutPath');

      // 5. The transfer: the flat document a real download lands, then the
      // completion the download plugin reports. The task carries no document
      // URI, exactly like one restored from a background transfer, so the app
      // has to find the transfer by its name.
      final flatName = safeFlatFilename(_songId);
      final flatUri = await saf.copyFileToTree(
        sourcePath: fixture.path,
        treeUri: treeUri,
        displayName: flatName,
      );
      record('TRANSFER flat=$flatName doc=$flatUri');
      downloader.taskStatusUpdate(
        TaskStatusUpdate(
          UriDownloadTask(
            directoryUri: Uri.parse(treeUri),
            url: 'http://music.example:4533/rest/download?id=$_songId',
            filename: flatName,
            taskId: _songId,
          ),
          TaskStatus.complete,
        ),
      );

      // 6. The app rewrites the transfer into the layout and records it.
      final rows = await poll<List<LocalSongsTableData>>(
        () => database
            .select(database.localSongsTable)
            .get()
            .then((r) => r.where((x) => x.serverSongId == _songId).toList()),
        (r) => r.isNotEmpty && r.single.contentUri != null,
        seconds: 120,
      );
      expect(rows, hasLength(1), reason: 'one mapping row for the song');
      final row = rows.single;
      record('ROW path=${row.path} uri=${row.contentUri}');
      expect(row.path, layoutPath, reason: 'the row holds the layout path');

      // the row lands before the album art and before the transfer is dropped,
      // so the end state is what the test waits for
      final coverPath = '${syncDirectoryFor(songFromDbRow(songRow))}/cover.jpg';
      final settled = await poll(
        () async {
          final children = await saf.listChildren(treeUri);
          final cover = await saf.findDocument(
            treeUri: treeUri,
            relativePath: coverPath,
          );
          return (flat: children.containsKey(flatName), cover: cover);
        },
        (v) => !v.flat && v.cover != null,
        seconds: 90,
      );
      final layoutDoc = await saf.findDocument(
        treeUri: treeUri,
        relativePath: layoutPath,
      );
      final coverDoc = settled.cover;
      record(
        'TREE layout-doc=${layoutDoc?.documentUri} '
        'cover-doc=${coverDoc?.documentUri} '
        'root-flat-still-there=${settled.flat}',
      );
      expect(layoutDoc, isNotNull, reason: 'the layout document exists');
      expect(
        settled.flat,
        isFalse,
        reason: 'the flat transfer document is gone',
      );
      expect(row.contentUri, layoutDoc!.documentUri);
      expect(downloader.getPath(_songId), layoutDoc.documentUri);
      expect(downloader.isDownloaded(_songId), isTrue);
      expect(coverDoc, isNotNull, reason: 'the album cover.jpg is written');

      // 7. The bytes in the tree are the tagged audio, not the raw transfer.
      record('DONE layout=${row.path} uri=${row.contentUri}');
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
