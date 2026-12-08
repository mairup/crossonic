/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/ui/common/adaptive_dialog_action.dart';
import 'package:material_ui/material_ui.dart';

class ConfirmationDialog extends StatelessWidget {
  final String title;
  final String? message;
  final String yesBtnTitle;
  final String noBtnTitle;
  final String? cancelBtnTitle;
  const ConfirmationDialog._({
    required this.title,
    required this.message,
    required this.yesBtnTitle,
    required this.noBtnTitle,
    this.cancelBtnTitle,
  });

  static Future<bool> showCancel(
    BuildContext context, [
    String title = "Are you sure?",
    String? message,
  ]) async {
    final result = await showAdaptiveDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) {
        return ConfirmationDialog._(
          title: title,
          message: message,
          yesBtnTitle: "Yes",
          noBtnTitle: "Cancel",
        );
      },
    );
    return result ?? false;
  }

  static Future<bool?> showYesNo(
    BuildContext context, {
    String title = "Are you sure?",
    String? message,
    String yesBtnTitle = "Yes",
    String noBtnTitle = "No",
  }) async {
    final result = await showAdaptiveDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) {
        return ConfirmationDialog._(
          title: title,
          message: message,
          yesBtnTitle: yesBtnTitle,
          noBtnTitle: noBtnTitle,
        );
      },
    );
    return result;
  }

  static Future<bool?> showYesNoCancel(
    BuildContext context, {
    String title = "Are you sure?",
    String? message,
    String? cancelBtn,
    String yesBtnTitle = "Yes",
    String noBtnTitle = "No",
  }) async {
    final result = await showAdaptiveDialog<bool?>(
      context: context,
      barrierDismissible: true,
      builder: (context) {
        return ConfirmationDialog._(
          title: title,
          message: message,
          yesBtnTitle: yesBtnTitle,
          noBtnTitle: noBtnTitle,
          cancelBtnTitle: cancelBtn ?? "Cancel",
        );
      },
    );
    return result;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog.adaptive(
      title: Text(title),
      content: message != null ? Text(message!) : null,
      actions: [
        if (cancelBtnTitle != null)
          AdaptiveDialogAction(
            onPressed: () => Navigator.pop(context, null),
            child: Text(cancelBtnTitle!),
          ),
        AdaptiveDialogAction(
          onPressed: () => Navigator.pop(context, false),
          child: Text(noBtnTitle),
        ),
        AdaptiveDialogAction(
          onPressed: () => Navigator.pop(context, true),
          child: Text(yesBtnTitle),
        ),
      ],
    );
  }
}
