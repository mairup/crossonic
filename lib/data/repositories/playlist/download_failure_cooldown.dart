/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

/// Keeps a song whose last transfer failed out of the sync queue for a while.
///
/// A failed transfer is a server-side condition that usually persists for a
/// stretch: a source the server cannot transcode, a song deleted on the
/// server, a 500 on the stream request. The sync runs on every favorites
/// change, app start and quality change, so re-enqueueing the same failing
/// song on every pass is a loop that transfers nothing and keeps asking the
/// server for the same transcode. A success clears the marker; a deliberate
/// cancel (the song left the library) is not a failure and is never marked.
///
/// In memory only: after a restart every song is tried once again, which is
/// the right behaviour after a server change.
class DownloadFailureCooldown {
  final Duration cooldown;

  final Map<String, DateTime> _failedAt = {};

  DownloadFailureCooldown({this.cooldown = const Duration(minutes: 30)});

  /// Records a failed transfer for [songId]. A repeated failure restarts the
  /// window: the queue keeps backing off while the song keeps failing.
  void mark(String songId, [DateTime? at]) {
    _failedAt[songId] = at ?? DateTime.now();
  }

  /// Whether [songId] is inside its cooldown window at [now].
  bool active(String songId, [DateTime? now]) {
    final failed = _failedAt[songId];
    if (failed == null) {
      return false;
    }
    return (now ?? DateTime.now()).difference(failed) < cooldown;
  }

  /// A successful transfer clears the marker, so the next failure starts a
  /// fresh window.
  void clear(String songId) {
    _failedAt.remove(songId);
  }

  /// Clears every marker: the library was reset, so nothing has failed.
  /// Returns how many markers were cleared, so a retry can report how many
  /// songs it tried again.
  int clearAll() {
    final count = _failedAt.length;
    _failedAt.clear();
    return count;
  }
}
