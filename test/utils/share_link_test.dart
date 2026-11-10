import 'dart:convert';
import 'dart:io';

import 'package:crossonic/utils/app_host.dart';
import 'package:crossonic/utils/share_link.dart';
import 'package:flutter_test/flutter_test.dart';

String _hostOf(String link) => Uri.parse(link).host;

String _appHostIn(String file) =>
    jsonDecode(File(file).readAsStringSync())['APP_HOST'] as String;

// the expected link for a route, built from the configured host. A build with
// no APP_HOST has no canonical domain, so its links are empty; the same
// expectations hold in both cases and nothing here depends on one deployment.
String _expected(String route, String id) =>
    appShareHost.isEmpty ? "" : "https://$appShareHost/$route/$id";

void main() {
  group('shareLink', () {
    // the host is build configuration: the gate runs the suite with
    // --dart-define-from-file, so appShareHost is the value the build was
    // configured with and every link must carry exactly that host.
    test('the link host is the configured app host', () {
      if (appShareHost.isEmpty) return;
      for (final link in [
        albumShareLink('mx1kQv9p'),
        artistShareLink('ar7z'),
        playlistShareLink('42'),
        songShareLink('s09'),
      ]) {
        expect(_hostOf(link), appShareHost);
      }
    });

    test('album link is the app release route', () {
      expect(albumShareLink('mx1kQv9p'), _expected('release', 'mx1kQv9p'));
    });

    test('artist link is the app artist route', () {
      expect(artistShareLink('ar7z'), _expected('artist', 'ar7z'));
    });

    test('playlist link is the app playlist route', () {
      expect(playlistShareLink('42'), _expected('playlist', '42'));
    });

    test('song link is the app song route', () {
      expect(songShareLink('s09'), _expected('song', 's09'));
    });

    test('an id containing a slash stays in one encoded segment', () {
      expect(songShareLink('mx1kQv9p/3'), _expected('song', 'mx1kQv9p%2F3'));
    });

    test('ids are percent-encoded, never split into extra path segments', () {
      if (appShareHost.isEmpty) return;
      final link = songShareLink('a b&c');
      expect(Uri.parse(link).pathSegments, ['song', 'a b&c']);
    });

    test('links carry no query parameters', () {
      for (final link in [
        albumShareLink('mx1kQv9p'),
        artistShareLink('ar7z'),
        playlistShareLink('42'),
        songShareLink('mx1kQv9p/3'),
      ]) {
        if (appShareHost.isEmpty) continue;
        expect(Uri.parse(link).query, isEmpty);
        expect(Uri.parse(link).pathSegments.length, 2);
      }
    });
  });

  group('app host configuration', () {
    // one value per target in the repo, consumed by the Dart builder and by
    // the Android manifest placeholder. Neither side may carry a host of its
    // own, and the two targets must be the two deployments.
    test('the dev config is the crossonic deployment', () {
      expect(_appHostIn('config/app_host.json'), 'crossonic.mairup.space');
    });

    test('the prod config is the music deployment', () {
      expect(_appHostIn('config/app_host.prod.json'), 'music.mairup.space');
    });

    test('the two targets are two different hosts', () {
      expect(
        _appHostIn('config/app_host.json'),
        isNot(_appHostIn('config/app_host.prod.json')),
      );
    });

    test('the link builder carries no host of its own', () {
      final source = File('lib/utils/share_link.dart').readAsStringSync();
      expect(source, isNot(contains('mairup.space')));
      expect(source, contains('appShareHost'));
    });

    test('no lib source hardcodes a share host', () {
      final hits = [
        for (final f in Directory('lib').listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              (f.readAsStringSync().contains('crossonic.mairup.space') ||
                  f.readAsStringSync().contains('music.mairup.space')))
            f.path,
      ];
      expect(hits, isEmpty);
    });

    test('the Android manifest takes the host from the placeholder', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, isNot(contains('mairup.space')));
      expect(manifest, contains(r'android:host="${appHost}"'));
    });

    test('a build with no configured host produces no link', () {
      // only true for a plain build with no --dart-define-from-file; the
      // share sheet is then a no-op, which is the documented fallback
      if (appShareHost.isNotEmpty) return;
      expect(albumShareLink('mx1kQv9p'), isEmpty);
    });
  });
}
