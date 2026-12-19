/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:js_interop';
import 'dart:typed_data';

// web ships as a transitive dependency of flutter_web_plugins; the download
// needs a real anchor element in the document and the fetch/stream API
// ignore: depend_on_referenced_packages
import 'package:web/web.dart' as web;

import 'package:crossonic/utils/download_cancellation.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';

/// Hands [url] to the browser as a download named [filename].
///
/// An anchor with a `download` attribute is the only way to name the saved
/// file: navigating to the URL would open the track in the browser's player
/// instead of saving it. A cross-origin [url] keeps the server's own
/// Content-Disposition name, so the name is a suggestion, not a guarantee.
void _saveFile(String url, String filename) {
  final anchor = web.document.createElement('a') as web.HTMLAnchorElement
    ..href = url
    ..download = filename
    ..style.display = 'none';
  web.document.body!.append(anchor);
  try {
    anchor.click();
  } finally {
    anchor.remove();
  }
}

/// Streams the bytes behind [url] with `fetch`, reports [onProgress] per
/// chunk, and hands the collected bytes to a Blob URL so the `download`
/// attribute is honoured.
///
/// The response is cross-origin, so an anchor on the raw URL would keep the
/// server's own name; a same-origin blob URL is the only way to give the file
/// the name we want, and it also gives the caller a real completion signal
/// instead of a fire-and-forget click. Aborts through [cancellation] on web
/// abort the request itself, so a cancel stops pulling the body.
Future<Result<void>> saveUrlToDisk({
  required String url,
  required String filename,
  required String mimeType,
  DownloadProgress? onProgress,
  DownloadCancellation? cancellation,
  Uint8List Function(Uint8List bytes)? transformBytes,
}) async {
  final controller = web.AbortController();
  cancellation?.bind(() => controller.abort());
  try {
    final response = await web.window
        .fetch(url.toJS, web.RequestInit(signal: controller.signal))
        .toDart;
    if (!response.ok) return Result.error(ServerException(response.status));
    final length = int.tryParse(response.headers.get("content-length") ?? "");
    final body = response.body;
    if (body == null) {
      return const Result.error(AppException("The server sent no file"));
    }
    final reader = body.getReader() as web.ReadableStreamDefaultReader;
    final builder = BytesBuilder(copy: false);
    var received = 0;
    onProgress?.call(0, length);
    while (true) {
      if (cancellation?.isCanceled ?? false) {
        await reader.cancel().toDart; // stop pulling the body
        return const Result.error(CanceledException());
      }
      final chunk = await reader.read().toDart;
      if (chunk.done) break;
      final value = chunk.value;
      if (value != null) {
        final bytes = (value as JSUint8Array).toDart;
        builder.add(bytes);
        received += bytes.length;
        onProgress?.call(received, length);
      }
    }
    final rawBytes = builder.takeBytes();
    final outputBytes = transformBytes != null
        ? transformBytes(rawBytes)
        : rawBytes;
    // a same-origin blob URL is the only way to give the file the name we want
    final blob = web.Blob(
      [outputBytes.toJS].toJS,
      web.BlobPropertyBag(type: mimeType),
    );
    final objectUrl = web.URL.createObjectURL(blob);
    try {
      _saveFile(objectUrl, filename);
    } finally {
      web.URL.revokeObjectURL(objectUrl);
    }
    return const Result.ok(null);
  } catch (e) {
    if (cancellation?.isCanceled ?? false) {
      return const Result.error(CanceledException());
    }
    return Result.error(AppException("Download failed: $e"));
  } finally {
    cancellation?.unbind();
  }
}

/// The web client saves through the URL anchor path above; there is no bytes
/// path here, and the native save dialog does not exist on web.
Future<Result<String>> saveBytesToDisk({
  required String filename,
  required String mimeType,
  required Uint8List bytes,
}) async {
  return const Result.error(
    AppException("Saving files is not supported on this platform"),
  );
}
