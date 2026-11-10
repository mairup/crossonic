import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/src/config.dart';
import 'package:flutter_system_integration/src/github/github_service.dart';
import 'package:flutter_system_integration/src/key_value_store.dart';
import 'package:flutter_system_integration/src/log.dart';
import 'package:flutter_system_integration/src/version/version.dart';
import 'package:package_info_plus/package_info_plus.dart';

final _log = createLogger("VersionRepository");

class VersionRepository {
  static const _keyLastCheck = "version.last_check";
  static const _keyLatestVersionTag = "version.latest.tag";
  static const _keyLegacyLatestVersion = "version.latest";
  static const _keyCurrentVersion = "version.current";
  static const _minCheckInterval = Duration(hours: 3);

  static Version? _currentVersion;
  static Future<Version?>? _previousVersion;

  /// The fork's build number out of Android's version code.
  ///
  /// `flutter build apk --split-per-abi` prefixes the ABI to the version code
  /// (armeabi-v7a 1, arm64-v8a 2, x86 3, x86_64 4 => abi * 1000 + build), so a
  /// +20 install reports 2020 on arm64 and 4020 on x86_64. Recombining that
  /// value yields 0.5.3+2020, which no release tag (0.5.3+21) is ever newer
  /// than: every device concluded "You have the latest version" and never
  /// updated. A universal APK (build < 1000) is passed through unchanged.
  @visibleForTesting
  static int? buildNumberFromVersionCode(String? versionCode) {
    final raw = int.tryParse(versionCode ?? "");
    if (raw == null) return null;
    return raw >= 1000 ? raw % 1000 : raw;
  }

  static Future<Version> getCurrentVersion() async {
    if (_currentVersion != null) return _currentVersion!;
    final info = await PackageInfo.fromPlatform();
    // Android's versionName is the pubspec version without the +build part,
    // so recombine it: the fork counts its own releases in the build number
    // (0.5.3+19) and Version compares it as the revision
    final build = buildNumberFromVersionCode(info.buildNumber);
    final version = build == null || info.version.contains("+")
        ? info.version
        : "${info.version}+$build";
    return _currentVersion ??= Version.parse(version);
  }

  /// Returns the version of the previous app launch, null on the first
  /// launch, and records the current version for the next launch.
  ///
  /// The result is computed once per process, so all callers see the same
  /// version.
  static Future<Version?> getPreviousVersion(KeyValueStore keyValue) =>
      _previousVersion ??= _loadPreviousVersion(keyValue);

  static Future<Version?> _loadPreviousVersion(KeyValueStore keyValue) async {
    final current = await getCurrentVersion();
    final previous = await keyValue.loadObject(
      _keyCurrentVersion,
      Version.fromJson,
    );
    if (previous != current) {
      await keyValue.store(_keyCurrentVersion, current);
    }
    _log.fine("previous version: $previous, current version: $current");
    return previous;
  }

  @visibleForTesting
  static void resetPreviousVersion() => _previousVersion = null;

  final SystemIntegrationConfig _config;
  final GitHubService _github;
  final KeyValueStore _keyValue;

  VersionRepository({
    required this._config,
    required this._github,
    required this._keyValue,
  });

  Future<Version?> getLatestVersion({bool force = false}) async {
    final tag = await getLatestVersionTag(force: force);
    if (tag == null) {
      return null;
    }
    return Version.parse(tag);
  }

  Future<String?> getLatestVersionTag({bool force = false}) async {
    _log.finest("fetching latest version tag (force refresh: $force)");
    if (!force) {
      final lastCheck = await _keyValue.loadDateTime(_keyLastCheck);
      if (lastCheck != null &&
          DateTime.now().difference(lastCheck) < _minCheckInterval) {
        final latest = await _keyValue.loadString(_keyLatestVersionTag);
        if (latest != null) {
          _log.finest("returning cached version: $latest");
          return latest;
        }
        if (await _keyValue.loadString(_keyLegacyLatestVersion) == null) {
          _log.finest("no cached version available, returning null");
          return null;
        }
        await _keyValue.remove(_keyLegacyLatestVersion);
      }
    }

    _log.finest("fetching latest version tag from GitHub...");
    final tags =
        await _github.getRepositoryTagNames(
          owner: _config.githubOwner,
          repo: _config.githubRepo,
          pageSize: 30,
        ) ??
        [];
    (String, Version)? latest;
    for (final t in tags) {
      try {
        final v = Version.parse(t);
        if (!v.isFullVersion) continue;
        if (latest == null || v > latest.$2) latest = (t, v);
      } on InvalidVersion {
        continue;
      }
    }
    _log.fine("Fetched latest version: $latest");

    await _keyValue.store(_keyLastCheck, DateTime.now());
    if (latest != null) {
      _log.finest("storing latest version tag: ${latest.$1}");
      await _keyValue.store(_keyLatestVersionTag, latest.$1);
    } else {
      _log.finest("clearing latest version tag");
      await _keyValue.remove(_keyLatestVersionTag);
    }

    return latest?.$1;
  }
}
