/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/data/services/opensubsonic/exceptions.dart';
import 'package:crossonic/utils/result.dart';

/// Canonical JSON encoding for the local read-path goldens.
///
/// The golden capture test and the refactor parity test both serialize
/// through here so the two sides cannot drift apart:
///   * object keys are sorted recursively (no unordered map iteration leaks
///     into the bytes),
///   * ISO-8601 date-time strings are rewritten to their UTC `Z` form, so
///     the goldens do not depend on the machine time zone drift happens to
///     hand back,
///   * the output is indented and ends with a newline.
String canonicalGoldenJson(Object? value) {
  final encoded = const JsonEncoder.withIndent('  ').convert(
    _canonicalize(value),
  );
  return '$encoded\n';
}

/// Serializes a [Result] into its golden form: `Ok` values through their
/// model `toJson()`, `Err` values as an `{"error": ...}` descriptor.
Object? resultToJson(Result<Object?> result) => switch (result) {
  Ok(:final value) => value.toJsonSafe(),
  Err(:final error) => {'error': exceptionToJson(error)},
};

/// Serializes an exception into its golden form. [SubsonicException] carries
/// its error code and message; anything else degrades to its runtime type.
Object? exceptionToJson(Object error) => switch (error) {
  final SubsonicException exception => {
    'code': exception.code.code,
    'name': exception.code.name,
    'message': exception.message,
  },
  _ => {'type': error.runtimeType.toString()},
};

final _isoDateTimePattern = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$',
);

Object? _canonicalize(Object? value) {
  if (value is String) {
    if (!_isoDateTimePattern.hasMatch(value)) return value;
    return DateTime.parse(value).toUtc().toIso8601String();
  }
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: _canonicalize(value[key])};
  }
  if (value is List) {
    return [for (final element in value) _canonicalize(element)];
  }
  return value;
}

extension on Object? {
  Object? toJsonSafe() {
    final value = this;
    if (value == null) return null;
    return (value as dynamic).toJson();
  }
}