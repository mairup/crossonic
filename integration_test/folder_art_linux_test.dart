/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/cover/cover_repository.dart';
import 'package:crossonic/data/repositories/local_library/local_library_scanner.dart';
import 'package:crossonic/data/repositories/local_library/sync_folder_target.dart';
import 'package:crossonic/data/repositories/local_library/sync_library_writer.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/playlist/sync_layout.dart';
import 'package:crossonic/data/repositories/subsonic/models/date.dart';
import 'package:crossonic/data/repositories/subsonic/models/song.dart';
import 'package:crossonic/data/services/database/database.dart';
import 'package:crossonic/utils/result.dart';
import 'package:crossonic/main.dart' as app;
import 'package:crossonic/ui/common/cover_art.dart';
import 'package:crossonic/ui/main/main_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// The Linux desktop proof for card 13 (folder art): a folder of the user's
/// own untagged rips carries one `cover.jpg` per album, the scanner attaches
/// it to every track of that album, the album page renders it, and the sync
/// layout writer writes a real `cover.jpg` next to the files it lands.
///
/// The harness (`integration_test/tools/run_folder_art_linux_it.sh`) builds a
/// fresh app data dir and a fixture music folder with an untagged album before
/// it runs; the embedded-art album proves embedded art still wins.
const _untaggedDir = 'Other Artist/Solo EP (2022)';
const _untaggedTracks = [
  '01 - Solo.mp3',
  '02 - Live.m4a',
  '03 - Studio.opus',
  '05 - Encore.m4a',
  '06 - Acoustic.ogg',
];
const _embeddedAlbumDir = 'Test Artist/First Album (2019)';
const _embeddedTrack = '$_embeddedAlbumDir/01 - Opening Track.mp3';
const _writerAlbumDir = 'Desktop Artist/Desktop Album (2023)';

String _requiredEnv(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    fail('Missing required environment variable: $name');
  }
  return value;
}

String _musicDir() => _requiredEnv('CROSSONIC_TEST_MUSIC_DIR');

void _record(String line) {
  stdout.writeln(line);
  try {
    File(_requiredEnv('CROSSONIC_TEST_EVIDENCE')).writeAsStringSync(
      '$line\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {
    // Evidence is best-effort; a failed write must not fail the test.
  }
}

Future<bool> _waitFor(
  WidgetTester tester,
  bool Function() condition, {
  int seconds = 60,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 250));
    if (condition()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  await tester.pump(const Duration(milliseconds: 250));
  return condition();
}

Song _writerSong() => Song(
  id: 'server-desktop-1',
  coverId: 'server-cover-desktop',
  title: 'Desktop Song',
  displayArtist: 'Desktop Artist',
  artists: const [(id: 'artist-desktop', name: 'Desktop Artist')],
  album: const (id: 'album-desktop', name: 'Desktop Album'),
  genres: const ['Electronic'],
  duration: null,
  bpm: null,
  trackNr: 1,
  discNr: 1,
  trackGain: null,
  albumGain: null,
  fallbackGain: null,
  originalDate: null,
  releaseDate: Date(year: 2023),
  contentType: null,
  sampleRate: null,
  bitDepth: null,
  bitRate: null,
  suffix: 'ogg',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Linux desktop: folder art for an album of untagged files', (
    tester,
  ) async {
    final musicDir = _musicDir();
    final coverFile = File(p.join(musicDir, _untaggedDir, 'cover.jpg'));
    expect(
      coverFile.existsSync(),
      true,
      reason: 'the harness must seed the album cover.jpg',
    );
    final coverBytes = coverFile.readAsBytesSync();
    _record('RUN folder art proof, music=$musicDir');

    app.main();
    expect(
      await _waitFor(
        tester,
        () => find.byType(MainPage).evaluate().isNotEmpty,
        seconds: 120,
      ),
      true,
      reason: 'the app must open on home',
    );
    final ctx = tester.element(find.byType(MainPage));
    final db = Provider.of<Database>(ctx, listen: false);
    final covers = Provider.of<CoverRepository>(ctx, listen: false);

    // 1. The folder is set through the app's own sync-folder surface (what
    // the picker calls); the folder wiring points the library at it and scans
    // with dart:io.
    final downloader = Provider.of<SongDownloader>(ctx, listen: false);
    final set = await downloader.setSyncFolder(musicDir);
    expect(set, isA<Ok<void>>(), reason: 'the music folder must be accepted');
    final folderCoverId = folderCoverIdFor(_untaggedDir);
    var rows = <LocalSongsTableData>[];
    final deadline = DateTime.now().add(const Duration(seconds: 120));
    while (DateTime.now().isBefore(deadline)) {
      await tester.pump(const Duration(milliseconds: 250));
      final all = await db.select(db.localSongsTable).get();
      rows = all
          .where((row) => row.path.startsWith('$_untaggedDir/'))
          .toList();
      final indexed = rows.where((row) => row.state == 'indexed').toList();
      if (indexed.length == _untaggedTracks.length &&
          indexed.every((row) => row.hasCover)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    await MainPage.homeViewModel?.refreshAll();
    await tester.pump(const Duration(milliseconds: 500));
    // diagnostic: what the home page actually renders
    final visible = [
      for (final e in find.byType(Text).evaluate())
        if ((e.widget as Text).data?.trim().isNotEmpty ?? false)
          (e.widget as Text).data!.trim(),
    ];
    _record('HOME text: ${visible.take(40).join(" | ")}');
    _record(
      'SCAN rows=${rows.length} indexed='
      '${rows.where((r) => r.state == 'indexed').length} hasCover='
      '${rows.where((r) => r.hasCover).length}',
    );

    // 2. Every readable track of the untagged album carries the folder cover,
    // one id for the whole directory.
    final indexedRows = rows.where((row) => row.state == 'indexed').toList();
    expect(indexedRows, hasLength(_untaggedTracks.length));
    for (final row in indexedRows) {
      expect(row.hasCover, true, reason: row.path);
      expect(row.coverId, folderCoverId, reason: row.path);
    }
    for (final row in rows.where((row) => row.state != 'indexed')) {
      expect(row.hasCover, false, reason: row.path);
    }
    _record(
      'ROWS untagged coverId=$folderCoverId '
      'tracks=${indexedRows.map((r) => p.basename(r.path)).toList()}',
    );

    // 3. The runtime cover cache hands the image out for that id.
    final cached = await covers.readCoverBytes(folderCoverId, 1024);
    expect(cached, isNotNull, reason: 'the cover store must hold the image');
    expect(cached, coverBytes, reason: 'the stored bytes are the file bytes');

    // 4. Embedded art still wins on a desktop scan.
    final embedded = await (db.select(
      db.localSongsTable,
    )..where((t) => t.path.equals(_embeddedTrack))).getSingle();
    expect(embedded.hasCover, true);
    expect(embedded.coverId, embedded.uuid);
    _record(
      'EMBEDDED $_embeddedTrack coverId=uuid (folder cover.jpg ignored)',
    );

    // 5. The album feed the UI reads carries the folder cover.
    final albums = await db
        .customSelect(
          "SELECT album, album_artist, cover_source FROM local_albums "
          "WHERE album = 'Solo EP'",
        )
        .get();
    expect(albums, hasLength(1), reason: 'the album view must list Solo EP');
    // cover_source is COALESCE(cover_id, uuid) (views.drift, aligned with the
    // UI's _coverSource() in 372caac): for this folder-art album the tracks
    // carry the folder cover id, so the feed surfaces that id, not a uuid.
    final coverSource = albums.single.read<String>('cover_source');
    expect(
      coverSource,
      folderCoverId,
      reason: 'the album feed must carry the folder cover id',
    );
    _record('ALBUM feed Solo EP cover_source=$coverSource');

    // 6. The CoverArt widget the album grids use renders that cover: the real
    // provider loads the stored bytes and the image decodes.
    final frameworkErrors = <String>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) => frameworkErrors.add('${details.exception}');
    var decoded = false;
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Provider<CoverRepository>.value(
            value: covers,
            child: Scaffold(
              body: Center(
                child: CoverArt(
                  // 700 px asks the provider for the stored 1024 cover
                  size: 700,
                  coverId: folderCoverId,
                  placeholderIcon: Icons.music_note,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 80 && !decoded; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        final images = find.byType(RawImage).evaluate();
        decoded =
            images.isNotEmpty &&
            (images.first.widget as RawImage).image != null;
      }
    } finally {
      FlutterError.onError = previousOnError;
    }
    _record(
      'UI CoverArt decoded the folder cover: $decoded '
      '(framework errors: ${frameworkErrors.length})',
    );
    expect(decoded, true, reason: 'the cover widget must render the image');

    // 7. The layout writer writes a real cover.jpg next to the song it lands.
    final source = File(p.join(musicDir, '.crossonic-test-source.ogg'))
      ..writeAsBytesSync(
        File(p.join(musicDir, _untaggedDir, _untaggedTracks.last))
            .readAsBytesSync(),
      );
    addTearDown(() {
      if (source.existsSync()) source.deleteSync();
    });
    final writer = SyncLibraryWriter(
      database: db,
      folder: FileSystemSyncFolder(musicDir),
      coverBytes: (_) async => coverBytes,
    );
    final result = await writer.writeSong(
      _writerSong(),
      source,
      extension: '.ogg',
    );
    final writtenCover = File(p.join(musicDir, _writerAlbumDir, 'cover.jpg'));
    expect(writtenCover.existsSync(), true);
    final writtenBytes = writtenCover.readAsBytesSync();
    expect(writtenBytes.length, greaterThan(2));
    expect(writtenBytes.sublist(0, 2), [0xFF, 0xD8]);
    _record(
      'WRITE ${result.relativePath} -> album cover.jpg '
      '${writtenBytes.length} bytes (jpeg)',
    );
    final firstWrite = writtenCover.lastModifiedSync();
    await Future<void>.delayed(const Duration(seconds: 1));
    await writer.writeSong(
      _writerSong(),
      source,
      extension: '.ogg',
    );
    expect(
      writtenCover.lastModifiedSync(),
      firstWrite,
      reason: 'an unchanged cover must not be rewritten',
    );
    _record('WRITE second sync left the identical cover.jpg untouched');

    // the synced album directory is the one the layout names
    expect(syncDirectoryFor(_writerSong()), _writerAlbumDir);
  });
}
