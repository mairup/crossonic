/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// No browser and no DOM: native platforms keep the Flutter login form, so
// there is nothing to mount or unmount here.
bool mountDomLoginForm({
  required void Function(String username, String password) onSubmit,
}) {
  return false;
}

void unmountDomLoginForm() {}
