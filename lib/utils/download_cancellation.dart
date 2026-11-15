/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

/// Byte progress of a transfer: [received] bytes so far, [total] when the
/// server announced a size.
typedef DownloadProgress = void Function(int received, int? total);

/// Lets the UI abort a transfer that is already streaming. The transfer
/// checks [isCanceled] between chunks; a platform that can abort the request
/// itself (the browser's fetch) binds [bind] to do so.
class DownloadCancellation {
  bool _canceled = false;
  void Function()? _onCancel;

  bool get isCanceled => _canceled;

  void cancel() {
    if (_canceled) return;
    _canceled = true;
    final onCancel = _onCancel;
    _onCancel = null;
    onCancel?.call();
  }

  void bind(void Function() onCancel) {
    if (_canceled) {
      onCancel();
      return;
    }
    _onCancel = onCancel;
  }

  void unbind() => _onCancel = null;
}
