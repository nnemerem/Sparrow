/// Splits a post caption into plain text plus tappable `#hashtag` and `@mention`
/// tokens, so the feed can open the dedicated result page for each one.
enum CaptionSegmentKind { text, hashtag, mention }

class CaptionSegment {
  const CaptionSegment(this.text, this.kind);

  /// The raw slice, including its `#` or `@` sigil.
  final String text;

  final CaptionSegmentKind kind;

  /// The sigil-free value (`sunset`, `ada`), suitable for a route parameter.
  String get value => text.substring(1);
}

final RegExp _captionToken = RegExp(r'[#@][A-Za-z0-9_]+');

/// True when [unit] is a word character, a dot or a sigil, i.e. a character a
/// token may not start right after.
bool _isLinkBoundary(String text, int start, String token) {
  if (start == 0) return true;
  final previous = text.codeUnitAt(start - 1);
  final isWord = (previous >= 48 && previous <= 57) ||
      (previous >= 65 && previous <= 90) ||
      (previous >= 97 && previous <= 122) ||
      previous == 95; // '_'
  if (isWord) return false;
  if (token.startsWith('#')) {
    // `##tag` and `a#b` are not hashtags.
    return previous != 35; // '#'
  }
  // Mentions follow the story rule: never after a word character, a dot or
  // another `@`, so `a@b` and `a.b@c` stay plain text.
  return previous != 46 && previous != 64; // '.' '@'
}

/// Segments [caption] for rendering.
///
/// Plain text is never dropped: concatenating every [CaptionSegment.text]
/// reproduces the input exactly.
List<CaptionSegment> captionSegments(String caption) {
  if (caption.isEmpty) return const [];
  final segments = <CaptionSegment>[];
  var cursor = 0;
  for (final match in _captionToken.allMatches(caption)) {
    final token = match.group(0)!;
    if (!_isLinkBoundary(caption, match.start, token)) continue;
    if (match.start > cursor) {
      segments.add(CaptionSegment(
        caption.substring(cursor, match.start),
        CaptionSegmentKind.text,
      ));
    }
    segments.add(CaptionSegment(
      token,
      token.startsWith('#')
          ? CaptionSegmentKind.hashtag
          : CaptionSegmentKind.mention,
    ));
    cursor = match.start + token.length;
  }
  if (cursor < caption.length) {
    segments.add(CaptionSegment(
      caption.substring(cursor),
      CaptionSegmentKind.text,
    ));
  }
  return segments;
}

/// Distinct hashtags in [caption], normalized for display and search.
List<String> captionHashtags(String caption) => captionSegments(caption)
    .where((segment) => segment.kind == CaptionSegmentKind.hashtag)
    .map((segment) => segment.value)
    .toSet()
    .toList();

/// Distinct mentioned usernames in [caption], lowercased like the profile
/// route resolves them.
List<String> captionMentions(String caption) => captionSegments(caption)
    .where((segment) => segment.kind == CaptionSegmentKind.mention)
    .map((segment) => segment.value.toLowerCase())
    .toSet()
    .toList();
