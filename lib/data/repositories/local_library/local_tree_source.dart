/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:isolate';

import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// File extensions the local library indexes.
const localAudioExtensions = <String>{'mp3', 'ogg', 'opus', 'flac', 'm4a'};

/// Whether [name] has a supported audio file extension (case-insensitive).
bool isLocalAudioFile(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return false;
  return localAudioExtensions.contains(name.substring(dot + 1).toLowerCase());
}

/// Standalone album cover names a music folder may carry, in the order a
/// directory with several of them is resolved.
const localFolderImageNames = [
  'cover.jpg',
  'folder.jpg',
  'cover.png',
  'folder.png',
];

/// Whether [name] (a file name or a folder-relative path) is a standalone
/// album cover image.
bool isLocalFolderImage(String name) {
  final base = p.posix.basename(name.replaceAll('\\', '/')).toLowerCase();
  return localFolderImageNames.contains(base);
}

/// Whether [relativePath] is a hidden dotfile/dot-directory or a half-written
/// `.tmp` transfer that neither filesystem nor SAF scans should index.
bool _isIgnoredLocalPath(String relativePath) {
  final normalized = relativePath.replaceAll('\\', '/');
  final segments = normalized.split('/');
  if (segments.any((segment) => segment.startsWith('.'))) return true;
  if (segments.last.toLowerCase().endsWith('.tmp')) return true;
  return false;
}

/// A single audio file discovered by a [LocalTreeSource].
class LocalTreeEntry {
  final String relativePath;
  final String? documentUri;
  final DateTime lastModified;
  final int size;
  final bool isTemporary;

  const LocalTreeEntry({
    required this.relativePath,
    required this.documentUri,
    required this.lastModified,
    required this.size,
    required this.isTemporary,
  });
}

/// Provides the audio files of a folder and a way to read them locally.
abstract class LocalTreeSource {
  /// Walks the tree once and returns both audio files and standalone folder
  /// cover images (see [localFolderImageNames]).
  Future<({List<LocalTreeEntry> audio, List<LocalTreeEntry> folderImages})>
  listAll();

  Future<List<LocalTreeEntry>> list();

  /// Every standalone album cover image under the root (see
  /// [localFolderImageNames]), so the scanner can attach art to a track that
  /// carries none of its own.
  Future<List<LocalTreeEntry>> listFolderImages();

  Future<File> materialize(LocalTreeEntry entry);
}

/// A [LocalTreeSource] backed by a plain filesystem directory.
class FileSystemTreeSource implements LocalTreeSource {
  final String root;

  FileSystemTreeSource(this.root);

  @override
  Future<({List<LocalTreeEntry> audio, List<LocalTreeEntry> folderImages})>
  listAll() async => _partitionEntries(await _files());

  @override
  Future<List<LocalTreeEntry>> list() async => (await listAll()).audio;

  @override
  Future<List<LocalTreeEntry>> listFolderImages() async =>
      (await listAll()).folderImages;

  /// Every file under the root, before any audio/cover filter is applied.
  Future<List<LocalTreeEntry>> _files() async {
    final directory = Directory(root);
    if (!await directory.exists()) {
      throw FileSystemException("Sync folder is not accessible", root);
    }
    if (kIsWeb) return _walk(root);
    return Isolate.run(() => _walk(root));
  }

  static Future<List<LocalTreeEntry>> _walk(String root) async {
    final entries = <LocalTreeEntry>[];
    final pending = <Directory>[Directory(root)];
    while (pending.isNotEmpty) {
      final dir = pending.removeLast();
      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        // Prune hidden dotfiles/dot-directories before descending so thumbnail
        // caches and `.sync` are never walked, and skip leftover `.tmp` files.
        if (name.startsWith('.')) continue;
        if (entity is Directory) {
          pending.add(entity);
          continue;
        }
        if (entity is! File) continue;
        if (name.toLowerCase().endsWith('.tmp')) continue;
        if (!isLocalAudioFile(name) && !isLocalFolderImage(name)) continue;
        final relativePath = p
            .relative(entity.path, from: root)
            .replaceAll(p.separator, '/');
        final stat = await entity.stat();
        entries.add(
          LocalTreeEntry(
            // One form for every platform: the stored path and local_songs.path
            // all speak forward slashes.
            relativePath: relativePath,
            documentUri: null,
            lastModified: stat.modified,
            size: stat.size,
            isTemporary: false,
          ),
        );
      }
    }
    return entries;
  }

  @override
  Future<File> materialize(LocalTreeEntry entry) async {
    return File(p.join(root, p.joinAll(entry.relativePath.split('/'))));
  }
}

/// A [LocalTreeSource] backed by an Android Storage Access Framework tree.
///
/// Documents are copied into a temporary directory before they can be read by
/// the tag parser, so [materialize] returns a temporary file the caller must
/// delete once it has been processed.
class SafTreeSource implements LocalTreeSource {
  final SyncFolderSafClient _saf;
  final String treeUri;
  final Future<Directory> Function() _tempDirectory;

  SafTreeSource(
    SyncFolderSafClient saf,
    this.treeUri, {
    Future<Directory> Function()? tempDirectory,
  }) : _saf = saf,
       _tempDirectory = tempDirectory ?? getTemporaryDirectory;

  @override
  Future<({List<LocalTreeEntry> audio, List<LocalTreeEntry> folderImages})>
  listAll() async {
    final entries = await _saf.listTree(treeUri);
    return _partitionEntries([
      for (final entry in entries)
        if (!_isIgnoredLocalPath(entry.relativePath))
          LocalTreeEntry(
            relativePath: entry.relativePath,
            documentUri: entry.documentUri,
            lastModified: entry.lastModified,
            size: entry.size,
            isTemporary: true,
          ),
    ]);
  }

  @override
  Future<List<LocalTreeEntry>> list() async => (await listAll()).audio;

  @override
  Future<List<LocalTreeEntry>> listFolderImages() async =>
      (await listAll()).folderImages;

  @override
  Future<File> materialize(LocalTreeEntry entry) async {
    final documentUri = entry.documentUri;
    if (documentUri == null) {
      throw ArgumentError.value(entry, 'entry', 'has no document URI');
    }
    final directory = await _tempDirectory();
    final file = File(
      p.join(
        directory.path,
        '${DateTime.now().microsecondsSinceEpoch}-${p.basename(entry.relativePath)}',
      ),
    );
    await _saf.copyDocumentToFile(
      sourceDocUri: documentUri,
      destPath: file.path,
    );
    return file;
  }
}

({List<LocalTreeEntry> audio, List<LocalTreeEntry> folderImages})
_partitionEntries(Iterable<LocalTreeEntry> entries) {
  final audio = <LocalTreeEntry>[];
  final folderImages = <LocalTreeEntry>[];
  for (final entry in entries) {
    if (isLocalAudioFile(entry.relativePath)) {
      audio.add(entry);
    } else if (isLocalFolderImage(entry.relativePath)) {
      folderImages.add(entry);
    }
  }
  return (audio: audio, folderImages: folderImages);
}

/// Resolves the [LocalTreeSource] for a stored folder setting, or null when
/// the folder cannot be scanned on this platform.
LocalTreeSource? treeSourceFor(String? folder, {SyncFolderSafClient? saf}) {
  if (folder == null || folder.isEmpty || kIsWeb) return null;
  if (isSafTreeUri(folder)) {
    return SafTreeSource(saf ?? MethodChannelSyncFolderSaf(), folder);
  }
  if (isBookmarkUri(folder)) return null;
  return FileSystemTreeSource(folder);
}
