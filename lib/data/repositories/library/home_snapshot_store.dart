/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/auth/server_config.dart';
import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/library/home_snapshot_codec.dart';
import 'package:crossonic/data/services/database/database.dart';

/// One persisted home section snapshot, as stored in `home_snapshot`.
class StoredHomeSnapshot {
  const StoredHomeSnapshot({
    required this.sectionKey,
    required this.sourceSignature,
    required this.payload,
    required this.computedAt,
  });

  final String sectionKey;
  final String sourceSignature;
  final String payload;

  /// Epoch milliseconds of the write.
  final int computedAt;
}

/// Reads and writes the `home_snapshot` cache and computes the source
/// signature every snapshot is stamped with.
///
/// The signature is one string: the local index generation (the
/// `local_index_generation` key_value row) plus the last-sync stamp of every
/// authenticated server. A snapshot whose signature no longer matches is
/// invalid — it still paints for the first frame, in the updating state, but
/// the background refresh replaces it and the row is rewritten under the
/// current signature.
class HomeSnapshotStore {
  HomeSnapshotStore({
    required this._database,
    required this._keyValue,
    required this._auth,
  });

  final Database _database;
  final KeyValueRepository _keyValue;
  final AuthRepository _auth;

  /// The key_value row counting local index generations: seeded with '0' by
  /// schema 20, bumped by the scan/maintenance path whenever the local index
  /// changes.
  static const String indexGenerationKey = 'local_index_generation';

  /// The per-server last-sync stamp row. Written when a rescan pass starts:
  /// the server's index is being rebuilt, so its content may have changed and
  /// snapshots stamped with an older signature are invalid. The local source
  /// carries no stamp of its own — its changes go through the index
  /// generation.
  static String serverStampKey(String serverId) =>
      'home_server_stamp:$serverId';

  /// The data version a snapshot must match to be served as final.
  Future<String> currentSignature() async {
    final generation = await _keyValue.loadInt(indexGenerationKey) ?? 0;
    final parts = <String>['gen:$generation'];
    for (final server in _servers()) {
      final stamp = await _keyValue.loadString(serverStampKey(server.id));
      parts.add('srv:${server.id}:${stamp ?? '-'}');
    }
    return parts.join('|');
  }

  /// Records that a rescan pass started for every authenticated server:
  /// stamps each with the current epoch milliseconds, invalidating the
  /// snapshots computed before it. Best-effort by design — a stamp that fails
  /// to write only costs one extra refresh next cold start, never a wrong
  /// paint.
  Future<void> noteRescanPass() async {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch.toString();
    for (final server in _servers()) {
      await _keyValue.store(serverStampKey(server.id), now);
    }
  }

  /// The servers a signature covers: the registry's authenticated non-local
  /// servers, in registry order — the same set the home's merged reads fan
  /// out over.
  List<ServerConfig> _servers() => [
    for (final server in _auth.servers)
      if (!server.isLocal &&
          server.id != AuthRepository.localServerId &&
          _auth.isServerAuthenticated(server.id))
        server,
  ];

  /// The stored row for [sectionKey], or null when the section was never
  /// snapshotted.
  Future<StoredHomeSnapshot?> read(String sectionKey) async {
    final row = await (_database.select(_database.homeSnapshotTable)
          ..where((t) => t.sectionKey.equals(sectionKey)))
        .getSingleOrNull();
    if (row == null) return null;
    return StoredHomeSnapshot(
      sectionKey: row.sectionKey,
      sourceSignature: row.sourceSignature,
      payload: row.payload,
      computedAt: row.computedAt,
    );
  }

  /// Persists [payload] under [signature] — but only when the stored row
  /// differs: an unchanged library (same signature, same payload) issues no
  /// write at all. Returns whether a row was written.
  Future<bool> saveIfChanged(
    String sectionKey,
    String signature,
    String payload,
  ) async {
    final existing = await read(sectionKey);
    if (existing != null &&
        existing.sourceSignature == signature &&
        existing.payload == payload) {
      return false;
    }
    await _database
        .into(_database.homeSnapshotTable)
        .insertOnConflictUpdate(
          HomeSnapshotTableCompanion.insert(
            sectionKey: sectionKey,
            sourceSignature: signature,
            payload: payload,
            computedAt: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
    return true;
  }
}

/// A snapshot hit: the stored items of a section and whether they are still
/// fresh — its signature matches the current source signature (and, for
/// seed-driven sections, its seed matches).
typedef HomeSnapshotHit<T> = ({List<T> items, bool fresh});

/// Everything one home section needs to persist its rendered models and
/// restore them on the next cold start.
///
/// The section identity is the [sectionKey]: the section plus its render
/// parameters (sort mode, page size), e.g. `releases:recentlyAdded:20`. The
/// draw seed is NOT part of the key — seed-driven sections keep one row and
/// compare the seed inside the payload instead, so the key space stays
/// bounded and a seed change reads as "stale", not as "unknown section".
class HomeSectionSnapshot<T> {
  const HomeSectionSnapshot({
    required this.sectionKey,
    required this.store,
    required this.pageSize,
    required this.encode,
    required this.decode,
    this.seedSensitive = false,
  });

  /// The `home_snapshot` primary key of this section.
  final String sectionKey;
  final HomeSnapshotStore store;

  /// The section's page size: [save] trims to it, so a snapshot never
  /// carries more than the section ever shows.
  final int pageSize;

  /// Serialises the section's items (with the draw seed) into the payload.
  final String Function(String? seed, List<T> items) encode;

  /// Decodes a stored payload, or null when it does not decode.
  final DecodedHomeSnapshot<T>? Function(String payload) decode;

  /// Whether the section draws with the home seed (the random sections).
  /// Seed-driven snapshots only count as fresh when the seed matches; a new
  /// launch draws a new seed, so the stored section paints for the first
  /// frame and the refresh replaces it.
  final bool seedSensitive;

  /// The stored snapshot when one exists and decodes, with whether it is
  /// still fresh: its signature matches the current source signature and —
  /// for seed-driven sections — its seed matches [seed]. Null when there is
  /// nothing to paint.
  Future<HomeSnapshotHit<T>?> load({String? seed}) async {
    final row = await store.read(sectionKey);
    if (row == null) return null;
    final decoded = decode(row.payload);
    if (decoded == null) return null;
    final signature = await store.currentSignature();
    final fresh =
        row.sourceSignature == signature &&
        (!seedSensitive || decoded.seed == seed);
    return (items: decoded.items, fresh: fresh);
  }

  /// Persists [items] under the current signature, trimmed to [pageSize].
  /// An unchanged library (same signature, same payload) issues no write.
  Future<void> save({String? seed, required List<T> items}) async {
    final trimmed = items.length > pageSize
        ? items.sublist(0, pageSize)
        : items;
    final signature = await store.currentSignature();
    await store.saveIfChanged(
      sectionKey,
      signature,
      encode(seedSensitive ? seed : null, trimmed),
    );
  }
}