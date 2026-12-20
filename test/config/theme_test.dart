/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/config/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('buildCrossonicTheme builds M3 light and dark themes with tokens', () {
    final light = buildCrossonicTheme(
      seedColor: Colors.blue,
      brightness: Brightness.light,
    );
    final dark = buildCrossonicTheme(
      seedColor: Colors.blue,
      brightness: Brightness.dark,
    );

    expect(light.useMaterial3, isTrue);
    expect(dark.useMaterial3, isTrue);
    expect(light.colorScheme.brightness, Brightness.light);
    expect(dark.colorScheme.brightness, Brightness.dark);
    expect(light.cardTheme.elevation, 0);
    expect(dark.cardTheme.elevation, 0);
    expect(light.navigationBarTheme.height, 68);
    expect(dark.dialogTheme.elevation, 0);
  });
}
