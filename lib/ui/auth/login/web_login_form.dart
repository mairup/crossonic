/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

// Browser password managers only see real DOM inputs, and canvaskit paints
// Flutter text fields onto a canvas. On web the login form is therefore a
// real HTML form in the document: the web implementation builds it from
// domLoginFormSpec(), appends it to the body, and wires its submit event to
// the login flow. Native builds have no DOM, so the noop implementation does
// nothing and keeps the Flutter form in charge.
//
// mountDomLoginForm and unmountDomLoginForm are documented here but defined
// by the platform file the conditional export selects.
export 'web_login_form_noop.dart'
    if (dart.library.ui_web) 'web_login_form_web.dart'
    show mountDomLoginForm, unmountDomLoginForm;
