/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// flutter_web_plugins exists only in web builds, so the canonical strategy
// is a stub here; main() guards the installation with kIsWeb, so this is
// never called on native platforms.
class CanonicalPathUrlStrategy {}

void setUrlStrategy(CanonicalPathUrlStrategy strategy) {}

// no browser on native platforms: the engine path accessor is null
String? currentBrowserPath() => null;

// no browser on native platforms: there is no opened address to read
Uri? initialBrowserLocation() => null;
