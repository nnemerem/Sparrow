import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/utils/search_results.dart';

void main() {
  group('search result paths', () {
    test('builds the hashtag destination under /search', () {
      expect(
        searchResultPath(SearchResultKind.hashtag, 'sunset'),
        '${SparrowConstants.routeSearch}/hashtag/sunset',
      );
    });

    test('encodes spaces and punctuation in location names', () {
      final path = searchResultPath(SearchResultKind.location, 'Kano City Mall');
      expect(path, '${SparrowConstants.routeSearch}/location/Kano%20City%20Mall');
      expect(isSearchResultPath(path), isTrue);
      expect(isSearchResultPath('${SparrowConstants.routeSearch}/location/'), isFalse);
    });

    test('builds the audio destination from an asset id', () {
      expect(
        searchResultPath(SearchResultKind.audio, 'asset-123'),
        '${SparrowConstants.routeSearch}/audio/asset-123',
      );
    });

    test('trims surrounding whitespace before encoding', () {
      expect(
        searchResultPath(SearchResultKind.hashtag, '  sunset  '),
        '${SparrowConstants.routeSearch}/hashtag/sunset',
      );
    });

    test('router patterns and builder paths agree', () {
      // The router declares these as relative sub-paths of /search; a path the
      // builder produces must match one of them exactly.
      final patterns = [
        '^${SparrowConstants.routeSearch}/hashtag/(?<tag>[^/]+)/?\$',
        '^${SparrowConstants.routeSearch}/location/(?<name>[^/]+)/?\$',
        '^${SparrowConstants.routeSearch}/audio/(?<audioId>[^/]+)/?\$',
      ];
      for (final kind in SearchResultKind.values) {
        final path = searchResultPath(kind, 'a%20b');
        expect(
          patterns.any((pattern) => RegExp(pattern).hasMatch(path)),
          isTrue,
          reason: '$kind produced $path',
        );
      }
    });

    test('non-result paths are not reported as results', () {
      expect(isSearchResultPath(SparrowConstants.routeSearch), isFalse);
      expect(
        isSearchResultPath('${SparrowConstants.routeSearch}/hashtag'),
        isFalse,
      );
      expect(isSearchResultPath('/feed/chirp/1'), isFalse);
    });
  });

  group('hashtag normalization', () {
    test('drops the sigil, trims and lowercases', () {
      expect(normalizeHashtag(' #Sunset '), 'sunset');
      expect(normalizeHashtag('#SUNSET'), 'sunset');
      expect(normalizeHashtag('sunset'), 'sunset');
    });
  });
}