import 'package:flutter/foundation.dart';
import 'package:flutter_system_integration/src/config.dart';
import 'package:flutter_system_integration/src/github/github_service.dart';
import 'package:flutter_system_integration/src/key_value_store.dart';
import 'package:flutter_system_integration/src/log.dart';
import 'package:flutter_system_integration/src/version/version.dart';
import 'package:flutter_system_integration/src/version_checking/version_checking_settings.dart';
import 'package:package_info_plus/package_info_plus.dart';

final _log = createLogger("VersionRepository");

class VersionRepository {
  static const _keyLastCheck = "version.last_check";
  static const _keyLatestVersionTag = "version.latest.tag";
  static const _keyLatestChannel = "version.latest.prereleases";
  static const _keyLegacyLatestVersion = "version.latest";
  static const _keyCurrentVersion = "version.current";
  static const _minCheckInterval = Duration(hours: 3);
  // the tag scan reads pages of this size newest-first, bounded so a scan
  // never walks the whole tag list
  static const _tagPageSize = 30;
  static const _maxTagPages = 5;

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
  final VersionCheckingSettings? _settings;

  VersionRepository({
    required this._config,
    required this._github,
    required this._keyValue,
    this._settings,
  });

  /// Read on every scan, so switching the channel in the settings applies to
  /// the next check.
  bool get _includePrereleases => _settings?.includePrereleases ?? false;

  Future<Version?> getLatestVersion({bool force = false}) async {
    final tag = await getLatestVersionTag(force: force);
    if (tag == null) {
      return null;
    }
    return Version.parse(tag);
  }

  Future<String?> getLatestVersionTag({bool force = false}) async {
    final includePrereleases = _includePrereleases;
    _log.finest(
      "fetching latest version tag (force refresh: $force, "
      "prereleases: $includePrereleases)",
    );
    if (!force) {
      final lastCheck = await _keyValue.loadDateTime(_keyLastCheck);
      // a tag cached for the other channel is no cache hit: it hides a newer
      // prerelease or offers one the user has opted out of, and the switch has
      // to show the selected channel's version right away
      final cachedIncludePrereleases =
          await _keyValue.loadBool(_keyLatestChannel) ?? false;
      if (cachedIncludePrereleases == includePrereleases &&
          lastCheck != null &&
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
    // Forgejo lists tags by commit date, newest first, and the dev beta
    // channel adds a beta tag on every dev publish, so the newest page can
    // be all prereleases: a single-page scan would find no full version and
    // every stable install would conclude it is up to date forever. Page
    // until a page yields a version for this channel, stop at the first
    // page that does, and stop at a page shorter than the page size, which
    // is the last page.
    (String, Version)? latest;
    for (int page = 1; page <= _maxTagPages; page++) {
      final tags = await _github.getRepositoryTagNames(
        owner: _config.githubOwner,
        repo: _config.githubRepo,
        pageSize: _tagPageSize,
        page: page == 1 ? null : page,
      );
      if (tags == null) break; // 304 Not Modified: nothing to scan
      for (final t in tags) {
        try {
          final v = Version.parse(t);
          if (!includePrereleases && !v.isFullVersion) continue;
          if (latest == null || v > latest.$2) latest = (t, v);
        } on InvalidVersion {
          continue;
        }
      }
      if (latest != null || tags.length < _tagPageSize) break;
    }
    _log.fine("Fetched latest version: $latest");

    // the check timestamp is the commit marker of a scan, so it is written
    // last: an interrupted scan leaves it stale and the next check refetches
    // instead of serving the tag half-written for another channel
    await _keyValue.store(_keyLatestChannel, includePrereleases);
    if (latest != null) {
      _log.finest("storing latest version tag: ${latest.$1}");
      await _keyValue.store(_keyLatestVersionTag, latest.$1);
    } else {
      _log.finest("clearing latest version tag");
      await _keyValue.remove(_keyLatestVersionTag);
    }
    await _keyValue.store(_keyLastCheck, DateTime.now());

    return latest?.$1;
  }
}
