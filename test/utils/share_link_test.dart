import 'package:crossonic/utils/share_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('shareLink', () {
    test('album link is the app release route', () {
      expect(
        albumShareLink('mx1kQv9p'),
        'https://crossonic.mairup.space/release/mx1kQv9p',
      );
    });

    test('artist link is the app artist route', () {
      expect(
        artistShareLink('ar7z'),
        'https://crossonic.mairup.space/artist/ar7z',
      );
    });

    test('playlist link is the app playlist route', () {
      expect(
        playlistShareLink('42'),
        'https://crossonic.mairup.space/playlist/42',
      );
    });

    test('song link is the app song route', () {
      expect(songShareLink('s09'), 'https://crossonic.mairup.space/song/s09');
    });

    test('an id containing a slash stays in one encoded segment', () {
      expect(
        songShareLink('mx1kQv9p/3'),
        'https://crossonic.mairup.space/song/mx1kQv9p%2F3',
      );
    });

    test('ids are percent-encoded, never split into extra path segments', () {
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
        expect(Uri.parse(link).query, isEmpty);
        expect(Uri.parse(link).pathSegments.length, 2);
      }
    });
  });
}
