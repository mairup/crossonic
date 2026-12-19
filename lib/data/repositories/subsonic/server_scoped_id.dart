/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

/// Server entity ids are namespaced `<serverId>:<serverEntityId>` so two
/// servers that share an id (Navidrome and a Subsonic server both have
/// song "1") stay distinct in the local database and in every id-keyed
/// table. Server-facing API calls always use the raw part.
String scopeId(String serverId, String rawId) {
  assert(!serverId.contains(':'), 'server id must not contain ":"');
  return "$serverId:$rawId";
}

/// The server part of [scopedId], or null when [scopedId] is not namespaced.
String? scopeServerId(String scopedId) {
  final separator = scopedId.indexOf(':');
  if (separator <= 0) return null;
  return scopedId.substring(0, separator);
}

/// The raw server entity id of [scopedId], unchanged when it is not namespaced.
String scopeRawId(String scopedId) {
  final separator = scopedId.indexOf(':');
  if (separator <= 0) return scopedId;
  return scopedId.substring(separator + 1);
}

/// The server id of the on-device personal library.
const String localLibraryServerId = "local";

/// Whether [scopedId] belongs to the on-device personal library. Its items
/// are already files on this device: they have no share link, nothing to
/// sync and nothing to download.
bool isLocalLibraryId(String scopedId) =>
    scopeServerId(scopedId) == localLibraryServerId;
