import 'package:sparrow/config/constants.dart';

/// Story mention helpers (`20261218000019_story_mentions.sql`).
///
/// A story caption may @-mention people. The database stores the resolved
/// profiles so the mention list is auditable, while the caption text stays the
/// source of truth for rendering.

/// Most people one story may mention.
const int maxStoryMentions = 20;

/// Usernames mentioned in [caption], in order, without duplicates.
List<String> storyMentionUsernames(String caption) {
  final usernames = <String>[];
  for (final match in SparrowConstants.mentionRegex.allMatches(caption)) {
    final username = match.group(1);
    if (username == null || username.isEmpty) continue;
    final alreadyListed = usernames.any(
      (existing) => existing.toLowerCase() == username.toLowerCase(),
    );
    if (!alreadyListed) usernames.add(username);
  }
  return usernames;
}

/// One run of a story caption: either plain text or an @mention.
class StoryMentionSegment {
  const StoryMentionSegment.text(this.text) : username = null;

  const StoryMentionSegment.mention(String username)
      : text = '@$username',
        username = username;

  final String text;
  final String? username;

  bool get isMention => username != null;
}

/// Splits [caption] into plain runs and mention runs, in order.
List<StoryMentionSegment> storyMentionSegments(String caption) {
  final segments = <StoryMentionSegment>[];
  var cursor = 0;
  for (final match in SparrowConstants.mentionRegex.allMatches(caption)) {
    if (match.start > cursor) {
      segments.add(StoryMentionSegment.text(caption.substring(cursor, match.start)));
    }
    final username = match.group(1);
    if (username != null && username.isNotEmpty) {
      segments.add(StoryMentionSegment.mention(username));
    }
    cursor = match.end;
  }
  if (cursor < caption.length) {
    segments.add(StoryMentionSegment.text(caption.substring(cursor)));
  }
  return segments;
}

/// True when [caption] mentions anyone.
bool hasStoryMentions(String caption) => storyMentionUsernames(caption).isNotEmpty;

/// Mention count label for the composer ("2 people mentioned").
String storyMentionCountLabel(int count) {
  if (count <= 0) return 'No mentions';
  if (count == 1) return '1 person mentioned';
  return '$count people mentioned';
}