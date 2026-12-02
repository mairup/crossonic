/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/subsonic/server_scoped_id.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("scopeId namespaces the raw id with the server id", () {
    expect(scopeId("server-a", "42"), "server-a:42");
  });

  test("scopeServerId returns the server part of a namespaced id", () {
    expect(scopeServerId("server-a:42"), "server-a");
  });

  test("scopeRawId returns the raw server entity id", () {
    expect(scopeRawId("server-a:42"), "42");
  });

  test("a scoped id round-trips through scopeServerId and scopeRawId", () {
    const server = "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d";
    const raw = "the raw id";
    final scoped = scopeId(server, raw);
    expect(scopeServerId(scoped), server);
    expect(scopeRawId(scoped), raw);
  });

  test("two servers sharing a raw id produce distinct namespaced ids", () {
    expect(scopeId("a", "1"), isNot(scopeId("b", "1")));
    expect(scopeServerId(scopeId("a", "1")), "a");
    expect(scopeServerId(scopeId("b", "1")), "b");
  });

  test("unscoped input passes through unchanged", () {
    expect(scopeServerId("plain"), isNull);
    expect(scopeRawId("plain"), "plain");
  });

  group("scopeId rejects a server id containing ':'", () {
    test("in debug mode via assertion", () {
      expect(() => scopeId("bad:id", "1"), throwsAssertionError);
    }, skip: !const bool.fromEnvironment("dart.vm.assertions"));
  });
}
