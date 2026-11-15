/*
 * Copyright 2024-2026 Julian Hofmann (+ Crossonic contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:crossonic/system_integration.dart';
import 'package:flutter_system_integration/flutter_system_integration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _MemoryKeyValueStore implements KeyValueStore {
  final Map<String, Object?> values = {};

  @override
  Future<void> store<T>(String key, T value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  Future<String?> loadString(String key) async => values[key] as String?;

  @override
  Future<bool?> loadBool(String key) async => values[key] as bool?;

  @override
  Future<DateTime?> loadDateTime(String key) async => values[key] as DateTime?;

  @override
  Future<T?> loadObject<T>(
    String key,
    T Function(Map<String, dynamic>) fromJson,
  ) async => values[key] as T?;
}

void main() {
  // guards the vendored flutter_system_integration patches: the fork counts
  // its releases in the +build part (0.5.3+19 = upstream 0.5.3 + fork build
  // 19) and the vendored Version must compare it as a revision
  test("Version parses and orders the fork's +build revisions", () {
    final v = Version.parse("v0.5.3+19");
    expect(v.major, 0);
    expect(v.minor, 5);
    expect(v.patch, 3);
    expect(v.revision, 19);
    expect(v.isFullVersion, isTrue);
    expect(v.toString(), "0.5.3+19");

    expect(Version.parse("0.5.3+19"), greaterThan(Version.parse("0.5.3+18")));
    expect(Version.parse("0.5.3+18"), greaterThan(Version.parse("0.5.3")));
    expect(Version.parse("0.5.3"), greaterThan(Version.parse("v0.5.2")));
    // an upstream release always beats any fork build of the older version
    expect(Version.parse("0.5.4"), greaterThan(Version.parse("0.5.3+99")));
    // pub forbids a 4th numeric component, so this must stay invalid
    expect(() => Version.parse("0.5.3.1"), throwsA(isA<InvalidVersion>()));
    // prereleases are still not full versions and get skipped by tag scans
    expect(Version.parse("0.5.3-fork.1").isFullVersion, isFalse);
    // non-numeric build metadata is ignored
    expect(Version.parse("0.5.3+abc").revision, 0);
  });

  test("split-per-abi version codes reduce to the fork build number", () {
    // flutter build apk --split-per-abi prefixes the ABI to the version code:
    // armeabi-v7a 1xxx, arm64-v8a 2xxx, x86 3xxx, x86_64 4xxx
    expect(VersionRepository.buildNumberFromVersionCode("2021"), 21);
    expect(VersionRepository.buildNumberFromVersionCode("1021"), 21);
    expect(VersionRepository.buildNumberFromVersionCode("4021"), 21);
    // a universal APK (and anything below the ABI range) is unchanged
    expect(VersionRepository.buildNumberFromVersionCode("21"), 21);
    expect(VersionRepository.buildNumberFromVersionCode(""), isNull);
    expect(VersionRepository.buildNumberFromVersionCode(null), isNull);

    // what getCurrentVersion builds for a +20 arm64 install, against the tag
    // that has to be offered to it
    final installed = Version.parse(
      "0.5.3+${VersionRepository.buildNumberFromVersionCode("2020")}",
    );
    expect(installed.toString(), "0.5.3+20");
    expect(Version.parse("v0.5.3+21"), greaterThan(installed));
    // and the ABI-inflated value it used to compute is what broke it
    expect(
      Version.parse("0.5.3+2020"),
      greaterThan(Version.parse("v0.5.3+21")),
    );
  });

  test("version checking and auto updates target the fork forge", () {
    expect(systemIntegrationConfig.githubOwner, "mai");
    expect(systemIntegrationConfig.githubRepo, "crossonic");
    expect(systemIntegrationConfig.githubApiBaseUri.host, "git.mairup.space");
    expect(systemIntegrationConfig.githubApiBaseUri.path, "/api/v1/");
    expect(systemIntegrationConfig.githubWebBaseUri.host, "git.mairup.space");
    expect(
      systemIntegrationConfig.releasesUrl.toString(),
      "https://git.mairup.space/mai/crossonic/releases",
    );
  });

  // open beta channel: dev publishes v0.5.3-beta+<build>, which has to be
  // newer than the previous stable build and older than its own release
  test("fork prerelease tags order against stable builds", () {
    final beta = Version.parse("v0.5.3-beta+23");
    expect(beta.isFullVersion, isFalse);
    expect(beta.revision, 23);
    expect(beta.prerelease, "beta");
    expect(beta.toString(), "0.5.3-beta+23");
    expect(beta, greaterThan(Version.parse("0.5.3+22")));
    expect(Version.parse("0.5.3+23"), greaterThan(beta));
    expect(beta, greaterThan(Version.parse("0.5.3-beta+22")));
  });

  // the vendored tag scan must page: Forgejo lists tags by commit date,
  // newest first, and every dev publish adds a beta tag, so the newest page
  // can be all prereleases and a single-page scan would hide the newest
  // release from every stable install
  group('tag scan pages past dev beta tags', () {
    late _MemoryKeyValueStore keyValue;
    late List<http.Request> requests;
    // page contents by page number (1-based); a page not listed is empty
    late Map<int, List<String>> pages;

    setUpAll(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      // GitHubService sends a User-Agent built from the current version
      PackageInfo.setMockInitialValues(
        appName: 'crossonic',
        packageName: 'org.crossonic.app',
        version: '0.5.3',
        buildNumber: '22',
        buildSignature: '',
      );
    });

    setUp(() {
      keyValue = _MemoryKeyValueStore();
      requests = [];
      pages = {};
    });

    VersionRepository buildScan() {
      final client = MockClient((request) async {
        requests.add(request);
        final page = int.parse(request.url.queryParameters['page'] ?? '1');
        return http.Response(
          jsonEncode([
            for (final t in pages[page] ?? const <String>[]) {"name": t},
          ]),
          200,
        );
      });
      return VersionRepository(
        config: systemIntegrationConfig,
        github: GitHubService(
          config: systemIntegrationConfig,
          httpClient: client,
        ),
        keyValue: keyValue,
      );
    }

    // a full page of prerelease tags, newest first
    List<String> betaPage(int newest, [int count = 30]) => [
          for (int i = 0; i < count; i++) "v0.5.3-beta+${newest - i}",
        ];

    test('release on page 2 is found after a full page of betas', () async {
      pages[1] = betaPage(52); // 30 dev betas, +52 down to +23
      pages[2] = ["v0.5.3+22", "v0.5.3+21"];
      final repo = buildScan();

      expect(await repo.getLatestVersionTag(), "v0.5.3+22");
      expect(requests, hasLength(2));
      expect(requests[0].url.path, "/api/v1/repos/mai/crossonic/tags");
      // page 1 stays the plain per_page request
      expect(requests[0].url.queryParameters, {"per_page": "30"});
      expect(requests[1].url.queryParameters, {"per_page": "30", "page": "2"});
    });

    test('stops at the first page that holds a release', () async {
      // a full page so only the found-release rule can stop the scan
      pages[1] = ["v0.5.3-beta+25", "v0.5.3+22", ...betaPage(24, 28)];
      pages[2] = ["v0.5.3+21"];
      final repo = buildScan();

      expect(await repo.getLatestVersionTag(), "v0.5.3+22");
      expect(requests, hasLength(1));
    });

    test('bounded when no page holds a release', () async {
      for (int p = 1; p <= 6; p++) {
        pages[p] = betaPage(30 * p); // every page is full
      }
      final repo = buildScan();

      expect(await repo.getLatestVersionTag(), isNull);
      expect(requests, hasLength(5));
      expect(
        requests.map((r) => r.url.queryParameters["page"]),
        [null, "2", "3", "4", "5"],
      );
    });

    test('the live tag list: newest release found under two fresh betas',
        () async {
      // captured 2026-11-15 from
      // https://git.mairup.space/api/v1/repos/mai/crossonic/tags?per_page=30
      // (24 tags, newest = v0.5.3-beta+23); the two betas on top are the
      // next dev publishes, exactly the case the paging fix is for
      pages[1] = [
        "v0.5.3-beta+25",
        "v0.5.3-beta+24",
        "v0.5.3-beta+23",
        "v0.5.3+22",
        "v0.5.3+21",
        "v0.5.3+20",
        "v0.5.3+19",
        "v0.5.3",
        "v0.5.2",
        "v0.5.1",
        "v0.5.0",
        "v0.4.0",
        "v0.3.0",
        "v0.2.2",
        "v0.2.1",
        "v0.2.0",
        "v0.1.0",
        "v0.0.9",
        "v0.0.8",
        "v0.0.7",
        "v0.0.6",
        "v0.0.5",
        "v0.0.4",
        "v0.0.3",
        "v0.0.2",
        "v0.0.1",
      ];
      final repo = buildScan();

      expect(await repo.getLatestVersionTag(), "v0.5.3+22");
    });
  });
}
