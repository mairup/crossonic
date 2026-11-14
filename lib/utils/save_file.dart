/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// Saving a file straight to the machine is a browser capability: the web
// client hands the URL to the browser's own download handling. Native builds
// have the offline download library instead (see SongDownloader), which owns
// its files, so there is nothing to save from the UI layer there.
export 'save_file_noop.dart'
    if (dart.library.ui_web) 'save_file_web.dart'
    show saveFile;
