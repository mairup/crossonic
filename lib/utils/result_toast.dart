/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/ui/common/toast.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:material_ui/material_ui.dart';

void toastResult(
  BuildContext context,
  Result result, {
  String? successMsg,
  bool logError = true,
}) {
  if (result is Err) {
    if (result.error is CanceledException) {
      // the user closed a dialog without acting: there is nothing to report
      // and nothing to log
      return;
    }
    if (logError) {
      Log.error("error result", e: result.error, tag: "Toast");
    }
    if (context.mounted) {
      switch (result.error) {
        case ConnectionException():
          Toast.show(context, "Failed to contact server");
        case AppException(:final message):
          // the message says what failed; a generic text hides it
          if (message.isNotEmpty) {
            Toast.show(context, message);
          } else {
            Toast.show(context, "An unexpected error occurred");
          }
        default:
          Toast.show(context, "An unexpected error occurred");
      }
    }
  } else if (successMsg != null && context.mounted) {
    Toast.show(context, successMsg);
  }
}
