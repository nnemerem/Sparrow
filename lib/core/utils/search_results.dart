import 'package:sparrow/config/constants.dart';

/// Dedicated result destinations reached from a discovery search, a caption
/// hashtag, a post's location label or a Reel's music chip.
///
/// Every entry point must go through [searchResultPath] so the encoded value
/// always matches the router's `:tag` / `:name` / `:audioId` parameters.
enum SearchResultKind { hashtag, location, audio }

/// Builds the router path for [value] under [kind].
///
/// Values are URL-encoded because tags, place names and audio ids may contain
/// spaces or punctuation that a path segment cannot carry verbatim.
String searchResultPath(SearchResultKind kind, String value) {
  final encoded = Uri.encodeComponent(value.trim());
  final base = SparrowConstants.routeSearch;
  switch (kind) {
    case SearchResultKind.hashtag:
      return '$base/hashtag/$encoded';
    case SearchResultKind.location:
      return '$base/location/$encoded';
    case SearchResultKind.audio:
      return '$base/audio/$encoded';
  }
}

/// Normalizes a caption hashtag: drops a leading `#`, trims and lowercases so
/// `#Sunset` and `#sunset` land on the same page.
String normalizeHashtag(String raw) {
  final trimmed = raw.trim();
  final withoutSigil =
      trimmed.startsWith('#') ? trimmed.substring(1) : trimmed;
  return withoutSigil.toLowerCase();
}

/// Whether [path] is one of the dedicated search result pages, used by guest
/// mode and by tests that assert deep links stay inside the shell.
bool isSearchResultPath(String path) {
  final base = SparrowConstants.routeSearch;
  return RegExp('^$base/(hashtag|location|audio)/[^/]+/?\$').hasMatch(path);
}
