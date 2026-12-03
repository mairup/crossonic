import 'dart:convert';
import 'dart:io';

import 'package:crossonic/utils/app_host.dart';
import 'package:crossonic/utils/share_link.dart';
import 'package:flutter_test/flutter_test.dart';

// the one host a share link may carry: links are user-facing, so they always
// open the production deployment, whichever build produced them
const String _canonicalHost = 'music.mairup.space';

String _hostOf(String link) => Uri.parse(link).host;

Map<String, dynamic> _configIn(String file) =>
    jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;

String? _valueIn(String file, String key) => _configIn(file)[key] as String?;

// the expected link for a route, built from the configured share host. A build
// with no APP_HOST has no canonical domain, so its links are empty; the same
// expectations hold in both cases and nothing here depends on one deployment.
String _expected(String route, String id) =>
    appShareHost.isEmpty ? "" : "https://$appShareHost/$route/$id";

void main() {
  group('shareLink', () {
    // the host is build configuration: the gate runs the suite with
    // --dart-define-from-file, so appShareHost is the value the build was
    // configured with and every link must carry exactly that host.
    test('the link host is the configured share host', () {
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

    test('a server-scoped id drops the sender\'s server namespace', () {
      // the link is handed to another device or person, where the sender's
      // random server registry id does not exist; only the raw id travels.
      expect(
        songShareLink('0b8f2a4e-1c3d-4f5a-9e6b-7c8d9e0f1a2b:s09'),
        _expected('song', 's09'),
      );
      expect(
        albumShareLink('local:folder-abc'),
        _expected('release', 'folder-abc'),
      );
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
    // per target: APP_HOST (+ ALT_HOST) is what the build claims in its intent
    // filter, SHARE_HOST is what its links carry. The claimed host may differ
    // per target; the share host may not, because a link leaves the app.
    for (final file in ['config/app_host.json', 'config/app_host.prod.json']) {
      test('$file shares the canonical host', () {
        expect(_valueIn(file, 'SHARE_HOST'), _canonicalHost);
      });
    }

    test('the dev config claims the dev deployment', () {
      expect(
        _valueIn('config/app_host.json', 'APP_HOST'),
        'crossonic.mairup.space',
      );
    });

    test('the dev config shares the canonical host, not the one it claims', () {
      // the bug this guards: a beta build that shares its own test deployment
      // hands recipients a link to the playground instead of the library
      expect(
        _valueIn('config/app_host.json', 'SHARE_HOST'),
        isNot(_valueIn('config/app_host.json', 'APP_HOST')),
      );
    });

    test('the dev config also claims the canonical host', () {
      // what a beta build shares, it must open: without the second claim a
      // link it produced lands in the browser on the device that made it
      expect(_valueIn('config/app_host.json', 'ALT_HOST'), _canonicalHost);
    });

    test('the prod config claims the host it shares', () {
      expect(_valueIn('config/app_host.prod.json', 'APP_HOST'), _canonicalHost);
    });

    test('the link builder reads the share host, not the claimed host', () {
      final source = File('lib/utils/app_host.dart').readAsStringSync();
      expect(source, contains("fromEnvironment('SHARE_HOST')"));
      expect(source, isNot(contains('mairup.space')));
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

    test('the Android manifest takes the hosts from the placeholders', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, isNot(contains('mairup.space')));
      expect(manifest, contains(r'android:host="${appHost}"'));
      expect(manifest, contains(r'android:host="${appHostAlt}"'));
    });

    test('the release pipeline checks the published share host', () {
      // the config alone is not the guard: the shipped binary is what shares,
      // so the pipeline reads the host back out of every artefact it publishes
      final script = File('scripts/release-fork.sh').readAsStringSync();
      expect(script, contains('assert_share_host'));
      expect(script, contains('SHARE_HOST'));
    });

    test('a build with no configured host produces no link', () {
      // only true for a plain build with no --dart-define-from-file; the
      // share sheet is then a no-op, which is the documented fallback
      if (appShareHost.isNotEmpty) return;
      expect(albumShareLink('mx1kQv9p'), isEmpty);
    });
  });
}
