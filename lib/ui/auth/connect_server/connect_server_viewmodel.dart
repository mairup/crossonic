/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:crossonic/data/repositories/auth/auth_repository.dart';
import 'package:crossonic/data/repositories/logger/log.dart';
import 'package:crossonic/data/repositories/web_config/web_server_config.dart';
import 'package:crossonic/utils/command.dart';
import 'package:crossonic/utils/exceptions.dart';
import 'package:crossonic/utils/result.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class InvalidServerException extends AppException {
  InvalidServerException(super.message);
}

class ConnectServerViewModel extends ChangeNotifier {
  final AuthRepository _authRepository;
  final WebServerConfig? _webConfig;

  late final Command1<void, Uri> connect;

  String? _serverUrl;
  String? get serverUrl => _serverUrl;

  bool _customServer = false;
  bool get customServer => _customServer;

  bool _connectFailed = false;
  bool get connectFailed => _connectFailed;

  bool _disposed = false;

  bool get useServerPicker => _webConfig != null;
  bool get locked => _webConfig?.lock ?? false;
  List<PredefinedServer> get serverOptions => _webConfig?.servers ?? [];
  Uri? get selectedServer => _serverUrl == null ? null : Uri.parse(_serverUrl!);

  ConnectServerViewModel({
    required this._authRepository,
    WebServerConfig? webConfig,
    // ignore: prefer_initializing_formals
  }) : _webConfig = webConfig {
    connect = Command1(_connect);
    final config = _webConfig;
    if (config != null && config.servers.isNotEmpty) {
      _serverUrl = config.defaultServer.url;
      if (config.lock) {
        connect.execute(config.defaultServer.uri);
      }
    } else {
      tryCurrentUrlOnWeb();
    }
  }

  void selectServer(PredefinedServer server) {
    _serverUrl = server.url;
    notifyListeners();
  }

  void setCustomServer(bool value) {
    if (locked || _customServer == value) return;
    _customServer = value;
    notifyListeners();
  }

  Future<void> tryCurrentUrlOnWeb() async {
    if (!kIsWeb) return;
    final uri = serverUrlFromBase(Uri.base);
    try {
      final response = await http.get(Uri.parse("$uri/rest/ping"));
      if (!_disposed &&
          response.body.contains("subsonic-response") &&
          (_serverUrl == null || _serverUrl!.isEmpty)) {
        _serverUrl = uri;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<Result<void>> _connect(Uri uri) async {
    if (_connectFailed) {
      _connectFailed = false;
      if (!_disposed) notifyListeners();
    }
    uri = Uri(
      scheme: uri.scheme,
      userInfo: uri.userInfo,
      host: uri.host,
      port: uri.port,
      path: uri.path.endsWith("/")
          ? uri.path.substring(0, uri.path.length - 1)
          : uri.path,
    );
    final result = await _authRepository.connect(uri);
    switch (result) {
      case Err():
        _connectFailed = true;
        if (!_disposed) notifyListeners();
        Log.error("Failed to connect to server", e: result.error);
        return Result.error(result.error);
      case Ok():
        return const Result.ok(null);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    connect.dispose();
    super.dispose();
  }
}

/// The server URL of the deployment that served the app.
///
/// Using the full location would fold a deep link's route (a share path like
/// `/release/` plus an id) into the server URL and break every API call, so
/// the share-link tail is stripped. Only the origin is not enough either: a
/// deployment under a subpath keeps its prefix, and every /rest call is made
/// below it.
String serverUrlFromBase(Uri base) {
  const shareRoots = {'release', 'artist', 'playlist', 'song'};
  final segments = base.pathSegments.where((s) => s.isNotEmpty).toList();
  final cut =
      segments.length >= 2 && shareRoots.contains(segments[segments.length - 2])
      ? segments.length - 2
      : segments.length;
  final path = '/${segments.take(cut).join('/')}';
  return Uri(
    scheme: base.scheme,
    userInfo: base.userInfo,
    host: base.host,
    port: base.port,
    path: path.endsWith('/') ? path.substring(0, path.length - 1) : path,
  ).toString();
}
