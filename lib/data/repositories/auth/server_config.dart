/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

class ServerConfig {
  final String id;
  final String label;
  final Uri uri;
  final bool isLocal;

  const ServerConfig({
    required this.id,
    required this.label,
    required this.uri,
    this.isLocal = false,
  });

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    return ServerConfig(
      id: json["id"] as String,
      label: json["label"] as String,
      uri: Uri.parse(json["uri"] as String),
      isLocal: json["local"] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {"id": id, "label": label, "uri": uri.toString(), "local": isLocal};
  }
}
