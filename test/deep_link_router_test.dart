import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/deep_link_router.dart';

void main() {
  group('normalizeSparrowDeepLink', () {
    test('routes a chirp link to the feed detail route', () {
      expect(
        normalizeSparrowDeepLink(Uri.parse('sparrow://chirp/abc-123')),
        '/feed/chirp/abc-123',
      );
    });

    test('routes a reel link to the reel detail route', () {
      expect(
        normalizeSparrowDeepLink(Uri.parse('sparrow://reel/reel-123')),
        '/reels/reel/reel-123',
      );
    });

    test('routes profile links and safely encodes usernames', () {
      expect(
        normalizeSparrowDeepLink(Uri.parse('sparrow://user/hello.world')),
        '/user/hello.world',
      );
    });

    test('preserves search query parameters', () {
      expect(
        normalizeSparrowDeepLink(Uri.parse('sparrow://search?q=birds')),
        '/search?q=birds',
      );
    });

    test('routes hashtag, location and audio links to their result pages', () {
      expect(
        normalizeSparrowDeepLink(Uri.parse('sparrow://hashtag/sunset')),
        '/search/hashtag/sunset',
      );
      expect(
        normalizeSparrowDeepLink(Uri.parse('sparrow://location/Kano%20City')),
        '/search/location/Kano%20City',
      );
      expect(
        normalizeSparrowDeepLink(Uri.parse('sparrow://audio/asset-9')),
        '/search/audio/asset-9',
      );
    });

    test('rejects unsupported or malformed links', () {
      expect(normalizeSparrowDeepLink(Uri.parse('https://example.com/chirp/1')), isNull);
      expect(normalizeSparrowDeepLink(Uri.parse('sparrow://chirp/')), isNull);
      expect(normalizeSparrowDeepLink(Uri.parse('sparrow://settings')), isNull);
    });
  });
}
