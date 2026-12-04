/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/utils/app_host.dart';
import 'package:crossonic/utils/web_base.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// A server the deployed web app offers in its login picker.
class PredefinedServer {
  final String url;
  final String label;
  final bool isDefault;

  PredefinedServer({
    required this.url,
    required this.label,
    this.isDefault = false,
  });

  Uri get uri => Uri.parse(url);
}

/// The web deployment's server picker, read from config.json served next to
/// index.html. When [lock] is set the app uses [defaultServer] and offers no
/// way to change the server.
class WebServerConfig {
  final List<PredefinedServer> servers;
  final bool lock;

  WebServerConfig({required this.servers, this.lock = false});

  /// The server the picker opens on: the one marked default, else the first.
  PredefinedServer get defaultServer =>
      servers.firstWhere((s) => s.isDefault, orElse: () => servers.first);
}

/// Parses the served config. Returns null when there is nothing to show: the
/// json is not a map, [servers] is missing, empty, or holds no usable URL. A
/// server is usable when its url parses to an http(s) URL with a host. A label
/// defaults to the host; the first entry marked default wins, else the first.
/// [lock] defaults to false.
WebServerConfig? parseWebServerConfig(Object? json) {
  if (json is! Map) return null;
  final rawServers = json['servers'];
  if (rawServers is! List) return null;

  final servers = <PredefinedServer>[];
  for (final raw in rawServers) {
    if (raw is! Map) continue;
    final url = raw['url'];
    if (url is! String) continue;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) continue;
    if (!uri.isScheme('http') && !uri.isScheme('https')) continue;

    final rawLabel = raw['label'];
    final label = rawLabel is String && rawLabel.isNotEmpty
        ? rawLabel
        : uri.host;
    servers.add(
      PredefinedServer(
        url: url,
        label: label,
        isDefault: raw['default'] == true,
      ),
    );
  }

  if (servers.isEmpty) return null;
  return WebServerConfig(servers: servers, lock: json['lock'] == true);
}

/// Resolves the server picker the login page offers.
///
/// On web it fetches config.json at the app's serving root; the root is the
/// deployment root index.html was served from (its `<base href>`), never the
/// route in the address bar, so a deep link does not fold the route into the
/// fetch path. Off web there is no served config, so the build's own hosts
/// ([appClaimedHosts]) are the picker: the deployments this build knows about,
/// with "Use another server" beside them. Returns null when nothing is
/// offered — a failed fetch, an unusable body, or a build with no defines —
/// and the app keeps its free-text server field.
Future<WebServerConfig?> loadWebServerConfig() async {
  if (!kIsWeb) return nativeServerConfig(appClaimedHosts);
  try {
    final response = await http.get(webAppBaseUri().resolve('config.json'));
    if (response.statusCode != 200) return null;
    return parseWebServerConfig(jsonDecode(response.body));
  } catch (_) {
    return null;
  }
}

/// The picker a native build shows for [hosts] (the build's claimed hosts,
/// see [appClaimedHosts]): each becomes an https server labelled by its host,
/// and the first one is the default. Null when no host is usable, which is
/// the case for a build made with no defines.
@visibleForTesting
WebServerConfig? nativeServerConfig(Iterable<String> hosts) {
  final servers = <PredefinedServer>[];
  for (final host in hosts) {
    final uri = Uri.tryParse('https://$host');
    if (uri == null || uri.host.isEmpty) continue;
    servers.add(
      PredefinedServer(
        url: uri.toString(),
        label: uri.host,
        isDefault: servers.isEmpty,
      ),
    );
  }
  if (servers.isEmpty) return null;
  return WebServerConfig(servers: servers);
}
