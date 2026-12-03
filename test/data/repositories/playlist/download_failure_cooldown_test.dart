/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/playlist/download_failure_cooldown.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const cooldown = Duration(minutes: 30);
  final t0 = DateTime(2026, 11, 18, 12);

  DownloadFailureCooldown build() => DownloadFailureCooldown(cooldown: cooldown);

  test('a song that never failed is not in cooldown', () {
    expect(build().active('s1', t0), isFalse);
  });

  test('a failed transfer keeps the song out of the queue', () {
    final c = build();
    c.mark('s1', t0);
    expect(c.active('s1', t0), isTrue);
    // a minute later the window is still open: the next sync pass skips it
    expect(
      c.active('s1', t0.add(const Duration(minutes: 1))),
      isTrue,
    );
  });

  test('the window expires and the song is eligible again', () {
    final c = build();
    c.mark('s1', t0);
    expect(c.active('s1', t0.add(cooldown - const Duration(seconds: 1))), isTrue);
    expect(c.active('s1', t0.add(cooldown)), isFalse);
  });

  test('a repeated failure restarts the window', () {
    final c = build();
    c.mark('s1', t0);
    c.mark('s1', t0.add(const Duration(minutes: 20)));
    // the second failure is the one the window counts from
    expect(c.active('s1', t0.add(const Duration(minutes: 49))), isTrue);
    expect(c.active('s1', t0.add(const Duration(minutes: 50))), isFalse);
  });

  test('a successful transfer clears the marker', () {
    final c = build();
    c.mark('s1', t0);
    c.clear('s1');
    expect(c.active('s1', t0), isFalse);
    // a later failure starts a fresh window on its own
    c.mark('s1', t0.add(const Duration(hours: 2)));
    expect(c.active('s1', t0.add(const Duration(hours: 2, minutes: 10))), isTrue);
  });

  test('clearing the library clears every cooldown', () {
    final c = build();
    c.mark('s1', t0);
    c.mark('s2', t0);
    expect(c.clearAll(), 2, reason: 'a retry reports how many songs it freed');
    expect(c.active('s1', t0), isFalse);
    expect(c.active('s2', t0), isFalse);
    expect(c.clearAll(), 0);
  });

  test("the default window is the sync's 30 minute back-off", () {
    final c = DownloadFailureCooldown();
    c.mark('s1', t0);
    expect(c.active('s1', t0.add(const Duration(minutes: 29, seconds: 59))), isTrue);
    expect(c.active('s1', t0.add(const Duration(minutes: 30))), isFalse);
    expect(c.cooldown, cooldown);
  });
}
