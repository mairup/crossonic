/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

package org.crossonic.app;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.DocumentsContract;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.ref.WeakReference;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class SyncFolderSaf {
    private static final String CHANNEL = "org.crossonic.app.sync_folder";
    private static final int REQUEST_CODE_PICK_SYNC_FOLDER = 0x5346;
    private static final String PROBE_PREFIX = "crossonic-write-probe-";
    private static final String DEFAULT_MIME_TYPE = "application/octet-stream";
    private static final int COPY_BUFFER_SIZE = 65536;
    private static final int MAX_TREE_DEPTH = 32;

    private static WeakReference<Activity> activityRef = new WeakReference<>(null);
    private static WeakReference<Activity> pendingPickActivityRef = new WeakReference<>(null);
    private static MethodChannel.Result pendingPickResult;
    private static final ExecutorService executor = Executors.newSingleThreadExecutor();
    private static final Handler mainHandler = new Handler(Looper.getMainLooper());

    private SyncFolderSaf() {
    }

    public static void register(@NonNull Context appContext, @NonNull BinaryMessenger messenger) {
        final Context context = appContext.getApplicationContext();
        final MethodChannel channel = new MethodChannel(messenger, CHANNEL);
        channel.setMethodCallHandler((call, result) -> onMethodCall(context, call, result));
    }

    public static void attachActivity(@NonNull Activity activity) {
        activityRef = new WeakReference<>(activity);
    }

    public static void detachActivity(@NonNull Activity activity) {
        final Activity current = activityRef.get();
        if (current == activity) {
            activityRef = new WeakReference<>(null);
        }
        final Activity pickActivity = pendingPickActivityRef.get();
        if ((current == activity || pickActivity == activity)
                && (activity.isFinishing() || !activity.isChangingConfigurations())) {
            clearPendingPick(null);
        }
    }

    private static void clearPendingPick(@Nullable String value) {
        final MethodChannel.Result pending = pendingPickResult;
        pendingPickResult = null;
        pendingPickActivityRef = new WeakReference<>(null);
        if (pending != null) {
            pending.success(value);
        }
    }

    public static boolean handleActivityResult(
            @NonNull Context context,
            int requestCode,
            int resultCode,
            @Nullable Intent data
    ) {
        if (requestCode != REQUEST_CODE_PICK_SYNC_FOLDER) {
            return false;
        }
        final MethodChannel.Result pending = pendingPickResult;
        pendingPickResult = null;
        pendingPickActivityRef = new WeakReference<>(null);
        if (pending == null) {
            return true;
        }
        if (resultCode != Activity.RESULT_OK || data == null || data.getData() == null) {
            pending.success(null);
            return true;
        }
        final Uri uri = data.getData();
        try {
            context.getContentResolver().takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            );
        } catch (SecurityException e) {
            pending.error("PERMISSION_DENIED", "Cannot persist access to the selected folder", null);
            return true;
        }
        pending.success(uri.toString());
        return true;
    }

    private static void onMethodCall(
            @NonNull Context context,
            @NonNull MethodCall call,
            @NonNull MethodChannel.Result result
    ) {
        switch (call.method) {
            case "pickDirectory" -> handlePickDirectory(call, result);
            case "validateTreeUri" -> {
                final String treeUri = call.argument("treeUri");
                executor.execute(() -> handleValidateTreeUri(context, treeUri, result));
            }
            case "listChildren" -> {
                final String treeUri = call.argument("treeUri");
                executor.execute(() -> handleListChildren(context, treeUri, result));
            }
            case "listTree" -> {
                final String treeUri = call.argument("treeUri");
                executor.execute(() -> handleListTree(context, treeUri, result));
            }
            case "findDocument" -> {
                final String treeUri = call.argument("treeUri");
                final String relativePath = call.argument("relativePath");
                executor.execute(() -> handleFindDocument(context, treeUri, relativePath, result));
            }
            case "deleteDocument" -> {
                final String documentUri = call.argument("documentUri");
                executor.execute(() -> handleDeleteDocument(context, documentUri, result));
            }
            case "copyFileToTree" -> {
                final String sourcePath = call.argument("sourcePath");
                final String treeUri = call.argument("treeUri");
                final String displayName = call.argument("displayName");
                final String existingDocUri = call.argument("existingDocUri");
                executor.execute(() -> handleCopyFileToTree(
                        context,
                        sourcePath,
                        treeUri,
                        displayName,
                        existingDocUri,
                        result
                ));
            }
            case "copyDocumentToFile" -> {
                final String sourceDocUri = call.argument("sourceDocUri");
                final String destPath = call.argument("destPath");
                executor.execute(() -> handleCopyDocumentToFile(context, sourceDocUri, destPath, result));
            }
            case "copyDocumentToTree" -> {
                final String sourceDocUri = call.argument("sourceDocUri");
                final String destTreeUri = call.argument("destTreeUri");
                final String displayName = call.argument("displayName");
                final String existingDocUri = call.argument("existingDocUri");
                executor.execute(() -> handleCopyDocumentToTree(
                        context,
                        sourceDocUri,
                        destTreeUri,
                        displayName,
                        existingDocUri,
                        result
                ));
            }
            case "ensureDirectory" -> {
                final String treeUri = call.argument("treeUri");
                final String relativePath = call.argument("relativePath");
                executor.execute(() -> handleEnsureDirectory(context, treeUri, relativePath, result));
            }
            default -> result.notImplemented();
        }
    }

    private static void handlePickDirectory(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        final Activity activity = activityRef.get();
        if (activity == null) {
            result.error("NO_ACTIVITY", "No active activity", null);
            return;
        }
        if (pendingPickResult != null) {
            final Activity pendingActivity = pendingPickActivityRef.get();
            if (pendingActivity == null
                    || pendingActivity != activity
                    || pendingActivity.isFinishing()
                    || pendingActivity.isDestroyed()) {
                clearPendingPick(null);
            } else {
                result.error("ALREADY_ACTIVE", "Folder picker is already active", null);
                return;
            }
        }
        final String initialUriStr = call.argument("initialUri");
        final Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
        intent.addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
        );
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Uri initial = null;
            if (initialUriStr != null && !initialUriStr.isEmpty()) {
                try {
                    final Uri parsed = Uri.parse(initialUriStr);
                    if (DocumentsContract.isTreeUri(parsed)) {
                        initial = DocumentsContract.buildDocumentUriUsingTree(
                                parsed,
                                DocumentsContract.getTreeDocumentId(parsed)
                        );
                    }
                } catch (Exception ignored) {
                }
            }
            if (initial == null) {
                initial = Uri.parse("content://com.android.externalstorage.documents/document/primary%3AMusic");
            }
            intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, initial);
        }
        pendingPickResult = result;
        pendingPickActivityRef = new WeakReference<>(activity);
        try {
            activity.startActivityForResult(intent, REQUEST_CODE_PICK_SYNC_FOLDER);
        } catch (Exception e) {
            pendingPickResult = null;
            pendingPickActivityRef = new WeakReference<>(null);
            result.error("PICKER_FAILED", e.getMessage(), null);
        }
    }

    private static void handleValidateTreeUri(
            @NonNull Context context,
            @Nullable String treeUriStr,
            @NonNull MethodChannel.Result result
    ) {
        if (treeUriStr == null || treeUriStr.isEmpty()) {
            postError(result, "INVALID_FOLDER", "Invalid folder URI");
            return;
        }
        try {
            final Uri treeUri = Uri.parse(treeUriStr);
            if (!"content".equals(treeUri.getScheme()) || !DocumentsContract.isTreeUri(treeUri)) {
                postError(result, "INVALID_FOLDER", "Invalid folder URI");
                return;
            }
            final ContentResolver resolver = context.getContentResolver();
            final Uri parentDocUri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    DocumentsContract.getTreeDocumentId(treeUri)
            );
            final String[] projection = new String[]{
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_MIME_TYPE
            };
            try (Cursor cursor = resolver.query(parentDocUri, projection, null, null, null)) {
                if (cursor == null || !cursor.moveToFirst()) {
                    postError(result, "INVALID_FOLDER", "Selected folder is not accessible");
                    return;
                }
                final String mimeType = cursor.getString(1);
                if (!DocumentsContract.Document.MIME_TYPE_DIR.equals(mimeType)) {
                    postError(result, "INVALID_FOLDER", "Selected location is not a folder");
                    return;
                }
            }
            Uri probe = null;
            try {
                final String probeName = PROBE_PREFIX + UUID.randomUUID().toString();
                probe = DocumentsContract.createDocument(
                        resolver,
                        parentDocUri,
                        DEFAULT_MIME_TYPE,
                        probeName
                );
                if (probe == null) {
                    postError(result, "INVALID_FOLDER", "Cannot write to selected folder");
                    return;
                }
                try (OutputStream out = resolver.openOutputStream(probe)) {
                    if (out == null) {
                        postError(result, "INVALID_FOLDER", "Cannot write to selected folder");
                        return;
                    }
                    out.flush();
                }
            } finally {
                if (probe != null) {
                    try {
                        DocumentsContract.deleteDocument(resolver, probe);
                    } catch (Exception ignored) {
                    }
                }
            }
            postSuccess(result, true);
        } catch (Exception e) {
            postError(result, "INVALID_FOLDER", e.getMessage() != null ? e.getMessage() : "Cannot access selected folder");
        }
    }

    private static void handleListChildren(
            @NonNull Context context,
            @Nullable String treeUriStr,
            @NonNull MethodChannel.Result result
    ) {
        if (treeUriStr == null || treeUriStr.isEmpty()) {
            postError(result, "INVALID_FOLDER", "Invalid folder URI");
            return;
        }
        try {
            final Uri treeUri = Uri.parse(treeUriStr);
            final Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
                    treeUri,
                    DocumentsContract.getTreeDocumentId(treeUri)
            );
            final Map<String, String> children = new HashMap<>();
            final String[] projection = new String[]{
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE
            };
            try (Cursor cursor = context.getContentResolver().query(childrenUri, projection, null, null, null)) {
                if (cursor != null) {
                    while (cursor.moveToNext()) {
                        final String docId = cursor.getString(0);
                        final String displayName = cursor.getString(1);
                        final String mimeType = cursor.getString(2);
                        if (docId == null || displayName == null) continue;
                        if (DocumentsContract.Document.MIME_TYPE_DIR.equals(mimeType)) continue;
                        final Uri docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId);
                        children.put(displayName, docUri.toString());
                    }
                }
            }
            postSuccess(result, children);
        } catch (Exception e) {
            postError(result, "LIST_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to list folder contents");
        }
    }

    private static void handleListTree(
            @NonNull Context context,
            @Nullable String treeUriStr,
            @NonNull MethodChannel.Result result
    ) {
        if (treeUriStr == null || treeUriStr.isEmpty()) {
            postError(result, "INVALID_FOLDER", "Invalid folder URI");
            return;
        }
        try {
            final Uri treeUri = Uri.parse(treeUriStr);
            final List<Map<String, Object>> entries = new ArrayList<>();
            final Set<String> visited = new HashSet<>();
            listTreeRecursive(
                    context.getContentResolver(),
                    treeUri,
                    DocumentsContract.getTreeDocumentId(treeUri),
                    "",
                    0,
                    visited,
                    entries
            );
            postSuccess(result, entries);
        } catch (Exception e) {
            postError(result, "LIST_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to list folder contents");
        }
    }

    private static void listTreeRecursive(
            @NonNull ContentResolver resolver,
            @NonNull Uri treeUri,
            @NonNull String parentDocId,
            @NonNull String parentPath,
            int depth,
            @NonNull Set<String> visited,
            @NonNull List<Map<String, Object>> out
    ) {
        if (depth >= MAX_TREE_DEPTH) return;
        if (!visited.add(parentDocId)) return;
        final Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId);
        final String[] projection = new String[]{
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                DocumentsContract.Document.COLUMN_SIZE
        };
        try (Cursor cursor = resolver.query(childrenUri, projection, null, null, null)) {
            if (cursor == null) return;
            while (cursor.moveToNext()) {
                final String docId = cursor.getString(0);
                final String displayName = cursor.getString(1);
                final String mimeType = cursor.getString(2);
                if (docId == null || displayName == null) continue;
                final long mtime = cursor.isNull(3) ? 0L : cursor.getLong(3);
                final long size = cursor.isNull(4) ? 0L : cursor.getLong(4);
                final String path = parentPath.isEmpty() ? displayName : parentPath + "/" + displayName;
                if (DocumentsContract.Document.MIME_TYPE_DIR.equals(mimeType)) {
                    listTreeRecursive(resolver, treeUri, docId, path, depth + 1, visited, out);
                    continue;
                }
                final Uri docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId);
                final Map<String, Object> entry = new HashMap<>();
                entry.put("path", path);
                entry.put("uri", docUri.toString());
                entry.put("mtime", mtime);
                entry.put("size", size);
                out.add(entry);
            }
        }
    }

    private static void handleFindDocument(
            @NonNull Context context,
            @Nullable String treeUriStr,
            @Nullable String relativePathStr,
            @NonNull MethodChannel.Result result
    ) {
        if (treeUriStr == null || treeUriStr.isEmpty()) {
            postError(result, "INVALID_FOLDER", "Invalid folder URI");
            return;
        }
        if (relativePathStr == null || relativePathStr.isEmpty()) {
            postSuccess(result, null);
            return;
        }
        try {
            final Uri treeUri = Uri.parse(treeUriStr);
            if (!DocumentsContract.isTreeUri(treeUri)) {
                postError(result, "INVALID_FOLDER", "Invalid folder URI");
                return;
            }
            final List<String> segments = new ArrayList<>();
            for (final String segment : relativePathStr.split("/")) {
                if (!segment.isEmpty()) {
                    segments.add(segment);
                }
            }
            if (segments.isEmpty()) {
                postSuccess(result, null);
                return;
            }
            final ContentResolver resolver = context.getContentResolver();
            String currentDocId = DocumentsContract.getTreeDocumentId(treeUri);
            for (int i = 0; i < segments.size() - 1; i++) {
                currentDocId = findChildDirectory(resolver, treeUri, currentDocId, segments.get(i));
                if (currentDocId == null) {
                    postSuccess(result, null);
                    return;
                }
            }
            final String leafName = segments.get(segments.size() - 1);
            final Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, currentDocId);
            final String[] projection = new String[]{
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                    DocumentsContract.Document.COLUMN_SIZE
            };
            try (Cursor cursor = resolver.query(childrenUri, projection, null, null, null)) {
                if (cursor != null) {
                    while (cursor.moveToNext()) {
                        final String docId = cursor.getString(0);
                        final String displayName = cursor.getString(1);
                        final String mimeType = cursor.getString(2);
                        if (docId == null || !leafName.equals(displayName)) continue;
                        if (DocumentsContract.Document.MIME_TYPE_DIR.equals(mimeType)) continue;
                        final long mtime = cursor.isNull(3) ? 0L : cursor.getLong(3);
                        final long size = cursor.isNull(4) ? 0L : cursor.getLong(4);
                        final Uri docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId);
                        final Map<String, Object> entry = new HashMap<>();
                        entry.put("path", String.join("/", segments));
                        entry.put("uri", docUri.toString());
                        entry.put("mtime", mtime);
                        entry.put("size", size);
                        postSuccess(result, entry);
                        return;
                    }
                }
            }
            postSuccess(result, null);
        } catch (Exception e) {
            postError(result, "FIND_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to find document");
        }
    }

    @Nullable
    private static String findChildDirectory(
            @NonNull ContentResolver resolver,
            @NonNull Uri treeUri,
            @NonNull String parentDocId,
            @NonNull String name
    ) {
        final Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId);
        final String[] projection = new String[]{
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE
        };
        try (Cursor cursor = resolver.query(childrenUri, projection, null, null, null)) {
            if (cursor != null) {
                while (cursor.moveToNext()) {
                    final String docId = cursor.getString(0);
                    final String displayName = cursor.getString(1);
                    final String mimeType = cursor.getString(2);
                    if (name.equals(displayName) && DocumentsContract.Document.MIME_TYPE_DIR.equals(mimeType)) {
                        return docId;
                    }
                }
            }
        }
        return null;
    }

    private static void handleDeleteDocument(
            @NonNull Context context,
            @Nullable String documentUriStr,
            @NonNull MethodChannel.Result result
    ) {
        if (documentUriStr == null || documentUriStr.isEmpty()) {
            postSuccess(result, false);
            return;
        }
        try {
            final boolean deleted = DocumentsContract.deleteDocument(
                    context.getContentResolver(),
                    Uri.parse(documentUriStr)
            );
            postSuccess(result, deleted);
        } catch (FileNotFoundException e) {
            postSuccess(result, false);
        } catch (Exception e) {
            postError(result, "DELETE_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to delete file");
        }
    }

    private static void handleEnsureDirectory(
            @NonNull Context context,
            @Nullable String treeUriStr,
            @Nullable String relativePathStr,
            @NonNull MethodChannel.Result result
    ) {
        if (treeUriStr == null || treeUriStr.isEmpty()) {
            postError(result, "INVALID_FOLDER", "Invalid folder URI");
            return;
        }
        try {
            final Uri treeUri = Uri.parse(treeUriStr);
            if (!DocumentsContract.isTreeUri(treeUri)) {
                postError(result, "INVALID_FOLDER", "Invalid folder URI");
                return;
            }
            final ContentResolver resolver = context.getContentResolver();
            String parentDocId = DocumentsContract.getTreeDocumentId(treeUri);
            final String relativePath = relativePathStr == null ? "" : relativePathStr;
            for (final String segment : relativePath.split("/")) {
                if (segment.isEmpty()) continue;
                parentDocId = findOrCreateDirectory(resolver, treeUri, parentDocId, segment);
            }
            // Preserve the granted root tree URI (`/tree/<rootDocId>/document/<parentDocId>`)
            // so subsequent createDocument calls stay within the persisted permission grant.
            final String childDocUri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    parentDocId
            ).toString();
            postSuccess(result, childDocUri);
        } catch (Exception e) {
            postError(result, "CREATE_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to create folder");
        }
    }

    /**
     * Returns the document id of the directory named {@code name} under
     * {@code parentDocId}, creating it when it does not exist.
     */
    private static String findOrCreateDirectory(
            @NonNull ContentResolver resolver,
            @NonNull Uri treeUri,
            @NonNull String parentDocId,
            @NonNull String name
    ) throws IOException {
        final String existing = findChildDirectory(resolver, treeUri, parentDocId, name);
        if (existing != null) {
            return existing;
        }
        final Uri parentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentDocId);
        final Uri created = DocumentsContract.createDocument(
                resolver,
                parentDocUri,
                DocumentsContract.Document.MIME_TYPE_DIR,
                name
        );
        if (created == null) {
            throw new IOException("Failed to create folder " + name);
        }
        return DocumentsContract.getDocumentId(created);
    }

    private static void handleCopyFileToTree(
            @NonNull Context context,
            @Nullable String sourcePath,
            @Nullable String treeUriStr,
            @Nullable String displayName,
            @Nullable String existingDocUri,
            @NonNull MethodChannel.Result result
    ) {
        if (sourcePath == null || treeUriStr == null || displayName == null) {
            postError(result, "INVALID_ARGUMENTS", "Missing arguments for copyFileToTree");
            return;
        }
        try (InputStream in = new FileInputStream(sourcePath)) {
            final String destUri = copyStreamToTree(
                    context,
                    context.getContentResolver(),
                    in,
                    Uri.parse(treeUriStr),
                    displayName,
                    existingDocUri
            );
            postSuccess(result, destUri);
        } catch (Exception e) {
            postError(result, "COPY_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to copy file");
        }
    }

    private static void handleCopyDocumentToTree(
            @NonNull Context context,
            @Nullable String sourceDocUri,
            @Nullable String destTreeUri,
            @Nullable String displayName,
            @Nullable String existingDocUri,
            @NonNull MethodChannel.Result result
    ) {
        if (sourceDocUri == null || destTreeUri == null || displayName == null) {
            postError(result, "INVALID_ARGUMENTS", "Missing arguments for copyDocumentToTree");
            return;
        }
        final ContentResolver resolver = context.getContentResolver();
        try (InputStream in = resolver.openInputStream(Uri.parse(sourceDocUri))) {
            if (in == null) {
                postError(result, "COPY_FAILED", "Cannot open source document");
                return;
            }
            final String destUri = copyStreamToTree(
                    context,
                    resolver,
                    in,
                    Uri.parse(destTreeUri),
                    displayName,
                    existingDocUri
            );
            postSuccess(result, destUri);
        } catch (Exception e) {
            postError(result, "COPY_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to copy file");
        }
    }

    private static void handleCopyDocumentToFile(
            @NonNull Context context,
            @Nullable String sourceDocUri,
            @Nullable String destPath,
            @NonNull MethodChannel.Result result
    ) {
        if (sourceDocUri == null || destPath == null) {
            postError(result, "INVALID_ARGUMENTS", "Missing arguments for copyDocumentToFile");
            return;
        }
        final File destFile = new File(destPath);
        final File parent = destFile.getParentFile();
        if (parent != null && !parent.exists() && !parent.mkdirs()) {
            postError(result, "COPY_FAILED", "Cannot create destination folder");
            return;
        }
        final File tmpFile = new File(destPath + ".tmp");
        try (InputStream in = context.getContentResolver().openInputStream(Uri.parse(sourceDocUri));
             OutputStream out = new FileOutputStream(tmpFile)) {
            if (in == null) {
                //noinspection ResultOfMethodCallIgnored
                tmpFile.delete();
                postError(result, "COPY_FAILED", "Cannot open source document");
                return;
            }
            copyStream(in, out);
        } catch (Exception e) {
            //noinspection ResultOfMethodCallIgnored
            tmpFile.delete();
            postError(result, "COPY_FAILED", e.getMessage() != null ? e.getMessage() : "Failed to copy file");
            return;
        }
        if (destFile.exists() && !destFile.delete()) {
            //noinspection ResultOfMethodCallIgnored
            tmpFile.delete();
            postError(result, "COPY_FAILED", "Cannot replace destination file");
            return;
        }
        if (!tmpFile.renameTo(destFile)) {
            //noinspection ResultOfMethodCallIgnored
            tmpFile.delete();
            postError(result, "COPY_FAILED", "Cannot finalize destination file");
            return;
        }
        postSuccess(result, true);
    }

    private static boolean isTreeScopedDocumentUri(@NonNull Context context, @NonNull Uri uri) {
        if (DocumentsContract.isDocumentUri(context, uri)) {
            return true;
        }
        final List<String> segments = uri.getPathSegments();
        return segments != null && segments.contains("document");
    }

    private static Uri resolveParentDocumentUri(@NonNull Context context, @NonNull Uri treeUri) {
        if (isTreeScopedDocumentUri(context, treeUri)) {
            return treeUri;
        }
        return DocumentsContract.buildDocumentUriUsingTree(
                treeUri,
                DocumentsContract.getTreeDocumentId(treeUri)
        );
    }

    private static String copyStreamToTree(
            @NonNull Context context,
            @NonNull ContentResolver resolver,
            @NonNull InputStream in,
            @NonNull Uri treeUri,
            @NonNull String displayName,
            @Nullable String existingDocUri
    ) throws IOException {
        final Uri parentDocUri = resolveParentDocumentUri(context, treeUri);
        Uri destUri = null;
        // Whether destUri points at a document this call created (safe to
        // delete on failure) or at an existing good file being overwritten
        // (must be kept: a truncated overwrite still beats no file at all).
        boolean createdDocument = false;
        OutputStream out = null;
        if (existingDocUri != null && !existingDocUri.isEmpty()) {
            try {
                final Uri candidate = Uri.parse(existingDocUri);
                out = resolver.openOutputStream(candidate, "wt");
                if (out != null) {
                    destUri = candidate;
                }
            } catch (Exception ignored) {
                // Leave the existing document in place: a failed overwrite must
                // not delete the last good copy. The createDocument branch below
                // writes a fresh file beside it.
            }
        }
        if (out == null) {
            destUri = DocumentsContract.createDocument(
                    resolver,
                    parentDocUri,
                    DEFAULT_MIME_TYPE,
                    displayName
            );
            if (destUri == null) {
                throw new IOException("Failed to create document for " + displayName);
            }
            createdDocument = true;
            out = resolver.openOutputStream(destUri);
            if (out == null) {
                try {
                    DocumentsContract.deleteDocument(resolver, destUri);
                } catch (Exception ignored) {
                }
                throw new IOException("Failed to open output stream for " + destUri);
            }
        }
        try (OutputStream os = out) {
            copyStream(in, os);
            return destUri.toString();
        } catch (IOException | RuntimeException e) {
            // Only remove a document this call created; an overwritten existing
            // file is kept so a partial write does not leave the song missing.
            if (createdDocument && destUri != null) {
                try {
                    DocumentsContract.deleteDocument(resolver, destUri);
                } catch (Exception ignored) {
                }
            }
            throw e;
        }
    }

    private static void copyStream(@NonNull InputStream in, @NonNull OutputStream out) throws IOException {
        final byte[] buffer = new byte[COPY_BUFFER_SIZE];
        int read;
        while ((read = in.read(buffer)) != -1) {
            out.write(buffer, 0, read);
        }
        out.flush();
    }

    private static void postSuccess(@NonNull MethodChannel.Result result, @Nullable Object value) {
        mainHandler.post(() -> result.success(value));
    }

    private static void postError(
            @NonNull MethodChannel.Result result,
            @NonNull String code,
            @Nullable String message
    ) {
        mainHandler.post(() -> result.error(code, message, null));
    }
}
