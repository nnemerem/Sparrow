/// Pure helpers for story highlights (`story_highlights` /
/// `highlight_stories` in `20261218000016_story_highlights.sql`).
///
/// Highlights are curated story collections that outlive the 24-hour window.
/// Queries embed the cover story as `cover:cover_story_id(...)` and the stories
/// as `story:story_id(...)`, but the helpers also accept flat rows so hand-built
/// maps still work.

/// Mirrors the database CHECK on `story_highlights.title`.
const int maxHighlightTitleLength = 40;

/// Mirrors the per-highlight story ceiling.
const int maxHighlightStories = 200;

/// Mirrors the per-account highlight ceiling.
const int maxHighlightsPerAccount = 50;

/// Trimmed highlight title, or null when it is missing/blank.
String? highlightTitle(Map<String, dynamic> highlight) {
  final title = highlight['title'];
  if (title is! String) return null;
  final trimmed = title.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// The story used as the highlight cover, or null when none is set.
String? highlightCoverStoryId(Map<String, dynamic> highlight) {
  final cover = highlight['cover_story_id'];
  if (cover is String && cover.isNotEmpty) return cover;
  final embedded = highlight['cover'];
  if (embedded is Map) {
    final id = embedded['id'];
    if (id is String && id.isNotEmpty) return id;
  }
  return null;
}

/// Cover image for the strip: the embedded cover story's thumbnail/media, or
/// the flat `cover_url` some queries provide.
String? highlightCoverUrl(Map<String, dynamic> highlight) {
  final embedded = highlight['cover'];
  if (embedded is Map) {
    final thumbnail = embedded['thumbnail_url'];
    if (thumbnail is String && thumbnail.isNotEmpty) return thumbnail;
    final media = embedded['media_url'];
    if (media is String && media.isNotEmpty) return media;
  }
  final flat = highlight['cover_url'];
  if (flat is String && flat.isNotEmpty) return flat;
  return null;
}

/// Whether [currentUserId] may edit or delete this highlight.
bool canManageHighlight(Map<String, dynamic> highlight, String? currentUserId) =>
    currentUserId != null && highlight['user_id'] == currentUserId;

/// Story rows in highlight order (position, then story id for stability).
/// Accepts either `{position, story: {...}}` join rows or plain story maps.
List<Map<String, dynamic>> orderedHighlightStories(List<dynamic> rows) {
  final entries = <(int, String, Map<String, dynamic>)>[];
  for (final row in rows) {
    if (row is! Map) continue;
    final story = row['story'] is Map ? Map<String, dynamic>.from(row['story'] as Map) : Map<String, dynamic>.from(row);
    final storyId = story['id']?.toString() ?? '';
    if (storyId.isEmpty) continue;
    final position = row['position'];
    entries.add((
      position is int ? position : 0,
      storyId,
      story,
    ));
  }
  entries.sort((a, b) {
    final byPosition = a.$1.compareTo(b.$1);
    return byPosition != 0 ? byPosition : a.$2.compareTo(b.$2);
  });
  return [for (final entry in entries) entry.$3];
}

/// "3 stories" / "1 story" for the editor and empty states.
String highlightStoryCountLabel(int count) =>
    '$count ${count == 1 ? 'story' : 'stories'}';