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

  const ServerConfig({
    required this.id,
    required this.label,
    required this.uri,
  });

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    return ServerConfig(
      id: json["id"] as String,
      label: json["label"] as String,
      uri: Uri.parse(json["uri"] as String),
    );
  }

  Map<String, dynamic> toJson() {
    return {"id": id, "label": label, "uri": uri.toString()};
  }
}
