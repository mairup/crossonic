/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/linking/folder_provenance_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late db.Database database;
  late FolderProvenanceRepository repo;

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    repo = FolderProvenanceRepository(database: database);
  });

  tearDown(() async {
    await database.close();
  });

  group('normalizeFolder', () {
    test('maps backslashes to forward slashes', () {
      expect(
        FolderProvenanceRepository.normalizeFolder(r'C:\Music\Sync'),
        'C:/Music/Sync',
      );
    });

    test('drops trailing slashes but keeps the root', () {
      expect(
        FolderProvenanceRepository.normalizeFolder('/music/sync///'),
        '/music/sync',
      );
      expect(FolderProvenanceRepository.normalizeFolder('/'), '/');
    });
  });

  group('FolderProvenanceRepository', () {
    test('record + serverForFolder round trip', () async {
      await repo.record('/music/sync', 'srvA');
      expect(await repo.serverForFolder('/music/sync'), 'srvA');
    });

    test('one row per normalized folder: trailing slash and separators', () async {
      await repo.record('/music/sync/', 'srvA');
      expect(await repo.serverForFolder('/music/sync'), 'srvA');
      final rows = await database.managers.folderProvenanceTable.get();
      expect(rows, hasLength(1));
    });

    test('re-recording moves the binding to the last server', () async {
      await repo.record('/music/sync', 'srvA');
      await repo.record('/music/sync', 'srvB');
      expect(await repo.serverForFolder('/music/sync'), 'srvB');
      final rows = await database.managers.folderProvenanceTable.get();
      expect(rows, hasLength(1));
    });

    test('an unbound folder has no server', () async {
      expect(await repo.serverForFolder('/music/sync'), isNull);
    });

    test('forget drops the binding only', () async {
      await repo.record('/music/sync', 'srvA');
      await repo.record('/music/other', 'srvA');
      await repo.forget('/music/sync');
      expect(await repo.serverForFolder('/music/sync'), isNull);
      expect(await repo.serverForFolder('/music/other'), 'srvA');
    });

    test('forget on an unbound folder is a no-op', () async {
      await repo.forget('/music/sync');
      expect(await repo.serverForFolder('/music/sync'), isNull);
    });

    test('matchedSongs starts at zero and bumps', () async {
      await repo.record('/music/sync', 'srvA');
      final before = await database.managers.folderProvenanceTable.get();
      expect(before.single.matchedSongs, 0);

      await repo.bumpMatched('/music/sync', 3);
      await repo.bumpMatched('/music/sync/', 2);
      final after = await database.managers.folderProvenanceTable.get();
      expect(after.single.matchedSongs, 5);
    });

    test('bumpMatched on an unbound folder or a zero count is a no-op', () async {
      await repo.bumpMatched('/music/sync', 3);
      await repo.record('/music/sync', 'srvA');
      await repo.bumpMatched('/music/sync', 0);
      await repo.bumpMatched('/music/sync', -1);
      final rows = await database.managers.folderProvenanceTable.get();
      expect(rows.single.matchedSongs, 0);
    });
  });
}