import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/utils/search_results.dart';

/// Converts Sparrow custom-scheme links into in-app GoRouter paths.
///
/// Supported links are limited to explicit destinations. Normal router auth
/// guards still run after normalization, including for the Create destination.
String? normalizeSparrowDeepLink(Uri uri) {
  if (uri.scheme != 'sparrow') return null;

  final host = uri.host.toLowerCase();
  final segments = uri.pathSegments;
  final route = switch (host) {
    'chirp' when segments.length == 1 && segments.first.isNotEmpty =>
      '${SparrowConstants.routeFeed}/chirp/${Uri.encodeComponent(segments.first)}',
    'reel' when segments.length == 1 && segments.first.isNotEmpty =>
      '${SparrowConstants.routeReels}/reel/${Uri.encodeComponent(segments.first)}',
    'user' when segments.length == 1 && segments.first.isNotEmpty =>
      '${SparrowConstants.routeUserProfile.replaceAll(':username', Uri.encodeComponent(segments.first))}',
    'search' when segments.isEmpty => SparrowConstants.routeSearch,
    'write' when segments.isEmpty => SparrowConstants.routeCreateChirp,
    // Result destinations mirror the in-app routes so a shared hashtag,
    // place or audio link opens the same page.
    'hashtag' when segments.length == 1 && segments.first.isNotEmpty =>
      searchResultPath(SearchResultKind.hashtag, segments.first),
    'location' when segments.length == 1 && segments.first.isNotEmpty =>
      searchResultPath(SearchResultKind.location, segments.first),
    'audio' when segments.length == 1 && segments.first.isNotEmpty =>
      searchResultPath(SearchResultKind.audio, segments.first),
    _ => null,
  };

  if (route == null) return null;
  return uri.hasQuery ? '$route?${uri.query}' : route;
}
