/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:crossonic/data/repositories/playlist/sync_folder_saf.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// One file inside the sync folder, addressed both by its folder-relative
/// path (the layout the app computes) and by the location it is read from
/// (an absolute path, or the content URI the SAF provider assigned).
class SyncFolderFile {
  const SyncFolderFile({
    required this.relativePath,
    required this.location,
    required this.lastModified,
    required this.size,
  });

  /// Path relative to the sync folder root, forward slashes.
  final String relativePath;

  /// Absolute filesystem path, or a `content://` document URI on Android SAF.
  final String location;

  final DateTime lastModified;
  final int size;
}

/// A file read out of the sync folder. A [temporary] file is a copy that the
/// caller must delete once it has processed it.
class MaterializedSyncFile {
  const MaterializedSyncFile({required this.file, required this.temporary});

  final File file;
  final bool temporary;
}

/// Where the sync library lives, abstracted over a plain filesystem folder
/// and an Android Storage Access Framework tree.
///
/// The writer never parses names back out of the folder: [writeFile] returns
/// the location the provider assigned, and that value is stored as the file's
/// authority. A provider that renames a document therefore cannot break the
/// mapping.
abstract class SyncFolderTarget {
  /// Whether [SyncFolderFile.location] is a SAF content URI (stored in the
  /// mapping row's `content_uri`) rather than an absolute path.
  bool get storesContentUri;

  /// Writes [source] to [relativePath], creating directories as needed,
  /// replacing the file at [existingLocation] when it is given, and returns
  /// where the file actually landed.
  Future<SyncFolderFile> writeFile(
    String relativePath,
    File source, {
    String? existingLocation,
  });

  /// Every file under the folder root, recursively.
  Future<List<SyncFolderFile>> listFiles();

  /// The file at [relativePath], or null when nothing is there. A targeted
  /// lookup, unlike [listFiles], so a single write does not need a full walk.
  Future<SyncFolderFile?> fileAt(String relativePath);

  /// Deletes the file at [location].
  Future<void> delete(String location);

  /// Reads [location] into a local file the caller can parse.
  Future<MaterializedSyncFile> materialize(String location);
}

/// A [SyncFolderTarget] over a plain filesystem directory.
class FileSystemSyncFolder implements SyncFolderTarget {
  FileSystemSyncFolder(this.root);

  static int _tempCounter = 0;

  final String root;

  @override
  bool get storesContentUri => false;

  @override
  Future<SyncFolderFile> writeFile(
    String relativePath,
    File source, {
    String? existingLocation,
  }) async {
    final destination = File(p.join(root, p.joinAll(relativePath.split('/'))));
    await destination.parent.create(recursive: true);
    // write to a unique sibling file and rename, so concurrent writes never
    // collide and a failed copy never leaves a half-written file behind
    final temporary = File(
      '${destination.path}.${DateTime.now().microsecondsSinceEpoch}'
      '.${_tempCounter++}.tmp',
    );
    try {
      await source.copy(temporary.path);
      await temporary.rename(destination.path);
    } catch (_) {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
      rethrow;
    }
    final stat = await destination.stat();
    return SyncFolderFile(
      relativePath: relativePath,
      location: destination.path,
      lastModified: stat.modified,
      size: stat.size,
    );
  }

  @override
  Future<List<SyncFolderFile>> listFiles() async {
    final directory = Directory(root);
    // A missing root is not an empty library: the drive may be unmounted. The
    // caller's cleanup would otherwise take every mapping row for a vanished
    // file and re-download the whole library. Fail instead.
    if (!await directory.exists()) {
      throw FileSystemException('sync folder is not available', root);
    }
    final files = <SyncFolderFile>[];
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final stat = await entity.stat();
      files.add(
        SyncFolderFile(
          relativePath: p
              .relative(entity.path, from: root)
              .replaceAll(p.separator, '/'),
          location: entity.path,
          lastModified: stat.modified,
          size: stat.size,
        ),
      );
    }
    return files;
  }

  @override
  Future<SyncFolderFile?> fileAt(String relativePath) async {
    final file = File(p.join(root, p.joinAll(relativePath.split('/'))));
    if (!await file.exists()) return null;
    final stat = await file.stat();
    return SyncFolderFile(
      relativePath: relativePath,
      location: file.path,
      lastModified: stat.modified,
      size: stat.size,
    );
  }

  @override
  Future<void> delete(String location) async {
    final file = File(location);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<MaterializedSyncFile> materialize(String location) async {
    return MaterializedSyncFile(file: File(location), temporary: false);
  }
}

/// A [SyncFolderTarget] over an Android Storage Access Framework tree.
class SafSyncFolder implements SyncFolderTarget {
  SafSyncFolder(
    this.saf,
    this.treeUri, {
    Future<Directory> Function()? tempDirectory,
  }) : _tempDirectory = tempDirectory ?? getTemporaryDirectory;

  static int _tempCounter = 0;

  final SyncFolderSafClient saf;
  final String treeUri;
  final Future<Directory> Function() _tempDirectory;

  @override
  bool get storesContentUri => true;

  @override
  Future<SyncFolderFile> writeFile(
    String relativePath,
    File source, {
    String? existingLocation,
  }) async {
    final displayName = p.posix.basename(relativePath);
    final relativeDirectory = p.posix.dirname(relativePath);
    final directoryUri = relativeDirectory == '.' || relativeDirectory.isEmpty
        ? treeUri
        : await saf.ensureDirectory(
            treeUri: treeUri,
            relativePath: relativeDirectory,
          );
    final location = await saf.copyFileToTree(
      sourcePath: source.path,
      treeUri: directoryUri,
      displayName: displayName,
      existingDocUri: existingLocation,
    );
    final stat = await source.stat();
    return SyncFolderFile(
      relativePath: relativePath,
      location: location,
      lastModified: DateTime.now(),
      size: stat.size,
    );
  }

  @override
  Future<List<SyncFolderFile>> listFiles() async {
    final entries = await saf.listTree(treeUri);
    return entries
        .map(
          (entry) => SyncFolderFile(
            relativePath: entry.relativePath,
            location: entry.documentUri,
            lastModified: entry.lastModified,
            size: entry.size,
          ),
        )
        .toList();
  }

  @override
  Future<SyncFolderFile?> fileAt(String relativePath) async {
    final entry = await saf.findDocument(
      treeUri: treeUri,
      relativePath: relativePath,
    );
    if (entry == null) return null;
    return SyncFolderFile(
      relativePath: relativePath,
      location: entry.documentUri,
      lastModified: entry.lastModified,
      size: entry.size,
    );
  }

  @override
  Future<void> delete(String location) async {
    await saf.deleteDocument(location);
  }

  @override
  Future<MaterializedSyncFile> materialize(String location) async {
    final directory = await _tempDirectory();
    final file = File(
      p.join(
        directory.path,
        'crossonic-sync-${DateTime.now().microsecondsSinceEpoch}'
        '-${_tempCounter++}',
      ),
    );
    await saf.copyDocumentToFile(sourceDocUri: location, destPath: file.path);
    return MaterializedSyncFile(file: file, temporary: true);
  }
}

/// Resolves the [SyncFolderTarget] for a stored folder setting, or null when
/// the folder cannot be written on this platform (web, or an iOS bookmark
/// the app cannot open as a folder). [tempDirectory] is where a SAF document
/// is copied for a tag write or a move; the platform's temporary directory by
/// default, injectable for a test run, which has no path_provider.
SyncFolderTarget? syncFolderTargetFor(
  String? folder, {
  SyncFolderSafClient? saf,
  Future<Directory> Function()? tempDirectory,
}) {
  if (folder == null || folder.isEmpty || kIsWeb) return null;
  if (folder.startsWith('content://')) {
    return SafSyncFolder(
      saf ?? MethodChannelSyncFolderSaf(),
      folder,
      tempDirectory: tempDirectory,
    );
  }
  if (folder.startsWith('urlbookmark://')) return null;
  return FileSystemSyncFolder(folder);
}
