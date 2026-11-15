/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/models/playlist.dart';
import 'package:crossonic/data/repositories/playlist/playlist_repository.dart';
import 'package:crossonic/ui/playlists/update/update_playlist_page.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class MockPlaylistRepository extends Mock implements PlaylistRepository {}

Playlist makePlaylist({
  String id = 'pl-1',
  String name = 'My Playlist',
  String? comment,
}) =>
    Playlist(
      id: id,
      name: name,
      comment: comment,
      songCount: 0,
      duration: Duration.zero,
      created: DateTime(2024),
      changed: DateTime(2024),
      coverId: null,
      download: false,
    );

void main() {
  late MockPlaylistRepository repo;

  setUp(() {
    repo = MockPlaylistRepository();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    String playlistId = 'pl-1',
    String playlistName = '',
    String playlistDescription = '',
  }) {
    return tester.pumpWidget(
      ChangeNotifierProvider<PlaylistRepository>.value(
        value: repo,
        child: MaterialApp(
          home: UpdatePlaylistPage(
            playlistId: playlistId,
            playlistName: playlistName,
            playlistDescription: playlistDescription,
          ),
        ),
      ),
    );
  }

  testWidgets(
      'cold boot without args fills the form from the loaded playlist',
      (tester) async {
    when(() => repo.getPlaylist('pl-1')).thenAnswer(
      (_) async => Result.ok((
        playlist: makePlaylist(name: 'Cool Mix', comment: 'Summer vibes'),
        tracks: const [],
      )),
    );

    await pumpPage(tester);
    await tester.pumpAndSettle();

    expect(find.text('Cool Mix'), findsOneWidget);
    expect(find.text('Summer vibes'), findsOneWidget);
  });

  testWidgets('in-app push keeps prefilling the form from its args',
      (tester) async {
    when(() => repo.getPlaylist('pl-1'))
        .thenAnswer((_) async => const Result.ok(null));

    await pumpPage(
      tester,
      playlistName: 'Pushed Name',
      playlistDescription: 'Pushed Description',
    );

    expect(find.text('Pushed Name'), findsOneWidget);
    expect(find.text('Pushed Description'), findsOneWidget);
  });
}
