/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/subsonic/music_folders_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:crossonic/data/services/opensubsonic/subsonic_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockAuthRepository extends Mock implements AuthRepository {}

class MockSubsonicService extends Mock implements SubsonicService {}

/// Music folder selection is a per-server preference, keyed by server id in
/// KeyValue so a folder chosen on one server never leaks onto another.
void main() {
  late db.Database database;
  late MockAuthRepository auth;
  late MockSubsonicService subsonic;
  late KeyValueRepository keyValue;
  late MusicFoldersRepository repository;

  ServerConfig server(String id) => ServerConfig(
    id: id,
    label: id,
    uri: Uri.parse("http://$id.example:4533"),
  );

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    auth = MockAuthRepository();
    subsonic = MockSubsonicService();
    keyValue = KeyValueRepository(database: database);
    when(() => auth.activeServerId).thenReturn("srvA");
    when(() => auth.servers).thenReturn([server("srvA"), server("srvB")]);
    when(() => auth.isServerAuthenticated(any())).thenReturn(true);
    repository = MusicFoldersRepository(
      auth: auth,
      subsonic: subsonic,
      keyValue: keyValue,
    );
  });

  tearDown(() async {
    await database.close();
  });

  test("selection for server A is not visible for server B", () async {
    await repository.select(1, serverId: "srvA");

    expect(repository.selectedFor("srvA"), {1});
    expect(repository.selectedFor("srvB"), isEmpty);
    expect(repository.selected, {1});
  });

  test("selection is stored per server under its own key", () async {
    await repository.select(1, serverId: "srvA");
    await repository.select(2, serverId: "srvB");

    expect(await keyValue.loadIntList("music_folders.selected_srvA"), [1]);
    expect(await keyValue.loadIntList("music_folders.selected_srvB"), [2]);
  });

  test("load restores each server's selection independently", () async {
    await repository.setSelected({1}, serverId: "srvA");
    await repository.setSelected({2, 3}, serverId: "srvB");

    final reloaded = MusicFoldersRepository(
      auth: auth,
      subsonic: subsonic,
      keyValue: keyValue,
    );
    await reloaded.load();

    expect(reloaded.selectedFor("srvA"), {1});
    expect(reloaded.selectedFor("srvB"), {2, 3});
  });

  test("deselect and clear only touch the given server", () async {
    await repository.setSelected({1, 2}, serverId: "srvA");
    await repository.setSelected({3}, serverId: "srvB");

    await repository.deselect(1, serverId: "srvA");

    expect(repository.selectedFor("srvA"), {2});
    expect(repository.selectedFor("srvB"), {3});

    await repository.clear(serverId: "srvA");

    expect(repository.selectedFor("srvA"), isEmpty);
    expect(repository.selectedFor("srvB"), {3});
  });
}
