/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// No browser to hand a file to: native downloads go through the offline
// download library, so saving from the UI layer is unsupported here.
bool saveFile(String url, String filename) => false;
