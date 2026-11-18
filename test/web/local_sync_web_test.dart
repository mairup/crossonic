/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

@TestOn('browser')
library;

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/playlist/song_downloader.dart';
import 'package:crossonic/data/repositories/subsonic/favorites_repository.dart';
import 'package:crossonic/data/repositories/subsonic/subsonic_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart'
    show KeyValueStore;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockDatabase extends Mock implements db.Database {}

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

class MockSubsonicRepository extends Mock implements SubsonicRepository {}

class MockKeyValueStore extends Mock implements KeyValueStore {}

class MockFavoritesRepository extends Mock implements FavoritesRepository {}

/// The browser has no offline library, so every local sync surface gates on
/// [SongDownloader.localSyncSupported] and renders nothing. The state API
/// must report the platform's absence as one consistent no-state, not a
/// half-state a page would draw.
void main() {
  SongDownloader makeDownloader() => SongDownloader(
    db: MockDatabase(),
    auth: MockAuthRepository(),
    subsonic: MockSubsonicService(),
    subsonicRepo: MockSubsonicRepository(),
    keyValue: MockKeyValueStore(),
    favorites: MockFavoritesRepository(),
  );

  test('the browser reports no local sync support', () {
    expect(makeDownloader().localSyncSupported, isFalse);
  });

  test('the browser accepts the setting as a no-op and reports empty progress', () async {
    final downloader = makeDownloader();

    final setting = await downloader.setFavoritesDownload(true);

    expect(setting, isA<Ok>());
    expect(downloader.downloadFavorites, isFalse);
    final progress = await downloader.syncProgress();
    expect(progress.total, 0);
    expect(progress.downloaded, 0);
    expect(progress.queued, 0);
    expect(progress.active, isFalse);
  });
}
