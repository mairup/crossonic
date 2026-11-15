/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';

/// Remembers where the last pointer press happened.
///
/// Flutter exposes no public "current pointer position" getter, so a popup that
/// should open at the cursor records it here: [PointerPositionListener] sits
/// once above the app and every press, mouse or touch, overwrites [last] with
/// global coordinates.
class PointerPositionTracker {
  static Offset? last;
}

/// Records every pointer press into [PointerPositionTracker.last].
class PointerPositionListener extends StatelessWidget {
  final Widget child;

  const PointerPositionListener({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (event) => PointerPositionTracker.last = event.position,
      child: child,
    );
  }
}
