/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// Moving the stored database aside is a platform capability: native builds
// rename the SQLite files so the old state survives for forensics, while the
// browser has no rename API for OPFS entries, so the web build removes the
// stored database (an app-driven reset — the user is never asked to clear
// storage by hand).
//
// quarantineDriftDatabase is documented here but defined by the platform
// file the conditional export selects.
export 'db_quarantine_native.dart'
    if (dart.library.ui_web) 'db_quarantine_web.dart'
    show quarantineDriftDatabase;