/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:crossonic/data/repositories/auth/encrypted_storage_linux.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/services/database/database.dart' as db;
import 'package:dbus_secrets/dbus_secrets.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockDBusSecrets extends Mock implements DBusSecrets {}

/// The secret service on a locked headless host answers `Unlock` with a
/// prompt path and then never delivers `Prompt.Completed`, so the package's
/// `unlock()` future never completes. Every storage call awaits that future,
/// which used to stall server registration forever; the bounded unlock has to
/// turn the hang into the database-storage fallback.
void main() {
  late db.Database database;
  late KeyValueRepository keyValue;

  setUp(() {
    database = db.Database(NativeDatabase.memory());
    keyValue = KeyValueRepository(database: database);
  });

  tearDown(() async {
    await database.close();
  });

  /// Fails the test instead of stalling on it when the storage call under
  /// test never returns, so a missing bound reads as a failure, not a hang.
  Future<T> bounded<T>(Future<T> future) {
    return future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail(
        "the storage call never returned: the dbus unlock is unbounded",
      ),
    );
  }

  test("a secret service that never answers falls back to database storage",
      () async {
    final dbusMock = MockDBusSecrets();
    when(() => dbusMock.initialize()).thenAnswer((_) async => true);
    // the hang: unlock() never completes, like Prompt.Completed never arriving
    when(() => dbusMock.unlock()).thenAnswer((_) => Completer<bool>().future);

    final storage = EncryptedStorageLinux(
      keyValueRepo: keyValue,
      secretsFactory: (_) => dbusMock,
      unlockTimeout: const Duration(milliseconds: 200),
    );

    await bounded(storage.write("token", "secret"));
    final value = await bounded(storage.read("token"));

    expect(value, "secret", reason: "the fallback must round-trip the value");
    // the value went to the database fallback, not to the secret service
    expect(
      await keyValue.loadString("encrypted_storage.token"),
      isNotNull,
      reason: "the fallback stores the encrypted value in the database",
    );
    verifyNever(() => dbusMock.set(any(), any()));
  });

  test("a secret service that never connects falls back to database storage",
      () async {
    final dbusMock = MockDBusSecrets();
    // the hang moves to initialize(): the session bus never answers
    when(() => dbusMock.initialize()).thenAnswer((_) => Completer<bool>().future);

    final storage = EncryptedStorageLinux(
      keyValueRepo: keyValue,
      secretsFactory: (_) => dbusMock,
      unlockTimeout: const Duration(milliseconds: 200),
    );

    await bounded(storage.write("token", "secret"));
    final value = await bounded(storage.read("token"));

    expect(value, "secret");
    verifyNever(() => dbusMock.unlock());
  });

  test("a refused unlock still falls back to database storage", () async {
    final dbusMock = MockDBusSecrets();
    when(() => dbusMock.initialize()).thenAnswer((_) async => true);
    when(() => dbusMock.unlock()).thenAnswer((_) async => false);

    final storage = EncryptedStorageLinux(
      keyValueRepo: keyValue,
      secretsFactory: (_) => dbusMock,
      unlockTimeout: const Duration(milliseconds: 200),
    );

    await bounded(storage.write("token", "secret"));
    final value = await bounded(storage.read("token"));

    expect(value, "secret");
    expect(await keyValue.loadString("encrypted_storage.token"), isNotNull);
    verifyNever(() => dbusMock.set(any(), any()));
  });

  test("a working secret service is used unchanged", () async {
    final dbusMock = MockDBusSecrets();
    when(() => dbusMock.initialize()).thenAnswer((_) async => true);
    when(() => dbusMock.unlock()).thenAnswer((_) async => true);
    when(() => dbusMock.set(any(), any())).thenAnswer((_) async => true);
    when(() => dbusMock.get("token")).thenAnswer((_) async => "from-keyring");

    final storage = EncryptedStorageLinux(
      keyValueRepo: keyValue,
      secretsFactory: (_) => dbusMock,
      unlockTimeout: const Duration(milliseconds: 200),
    );

    await bounded(storage.write("token", "secret"));
    final value = await bounded(storage.read("token"));

    // the happy path keeps using the secret service: nothing lands in the
    // database fallback and the writes go to dbus
    expect(value, "from-keyring");
    expect(
      await keyValue.loadString("encrypted_storage.token"),
      isNull,
      reason: "the happy path must not touch the database fallback",
    );
    verify(() => dbusMock.set("token", "secret")).called(1);
    verify(() => dbusMock.get("token")).called(1);
  });
}