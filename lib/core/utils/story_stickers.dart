import 'dart:ui' show Offset, Size;

import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/models/story_element.dart';
import 'package:sparrow/core/utils/search_results.dart';

/// Emoji offered by the story sticker tray.
///
/// Curated rather than the full CLDR set so the tray stays a single screen and
/// every entry renders in the system font as well as through the bundled
/// Microsoft vector set.
const List<String> storyStickerEmoji = [
  '😀', '😂', '🥹', '😍', '😎', '🤩',
  '🥳', '😭', '😡', '🥺', '😴', '🤯',
  '❤️', '🧡', '💛', '💚', '💙', '💜',
  '🖤', '🤍', '💔', '✨', '🔥', '💯',
  '🎉', '🎊', '🥂', '🍕', '🍔', '🍟',
  '☕', '🍵', '🍰', '🍩', '🍓', '🍉',
  '⚽', '🏀', '🎮', '🎧', '🎵', '🎬',
  '📸', '🌟', '🌈', '☀️', '🌙', '❄️',
  '🐶', '🐱', '🦋', '🌸', '🌴', '🚀',
];

/// Rendered square size of an emoji sticker on the story canvas.
const double storyStickerEmojiSize = 68;

/// Fallback box used to clamp a chip sticker inside the story canvas.
const Size storyStickerChipSize = Size(180, 44);

/// Default box used to clamp an emoji sticker inside the story canvas.
const Size storyStickerEmojiBox = Size(72, 72);

/// The box [element] occupies, used for clamping and hit-testing.
Size stickerBox(StoryElement element) =>
    element.stickerKind == StoryStickerKind.emoji
        ? storyStickerEmojiBox
        : storyStickerChipSize;

/// Keeps a sticker fully inside [canvas], allowing the tray to place or drag a
/// sticker without ever losing it off-screen.
Offset clampStickerPosition(
  Offset position,
  Size canvas, {
  Size box = storyStickerChipSize,
}) {
  final maxX = (canvas.width - box.width).clamp(0, double.infinity);
  final maxY = (canvas.height - box.height).clamp(0, double.infinity);
  return Offset(
    position.dx.clamp(0, maxX.toDouble()).toDouble(),
    position.dy.clamp(0, maxY.toDouble()).toDouble(),
  );
}

/// Centered starting position for a newly added sticker.
Offset stickerStartPosition(Size canvas, {Size box = storyStickerChipSize}) =>
    clampStickerPosition(
      Offset(
        (canvas.width - box.width) / 2,
        (canvas.height - box.height) / 2,
      ),
      canvas,
      box: box,
    );

/// The sticker text without its sigil, lowercased for routes and labels.
String stickerValue(StoryElement element) {
  final raw = element.content.trim();
  switch (element.stickerKind) {
    case StoryStickerKind.hashtag:
    case StoryStickerKind.mention:
      final value = raw.startsWith('#') || raw.startsWith('@')
          ? raw.substring(1)
          : raw;
      return value.toLowerCase();
    case StoryStickerKind.location:
      return raw;
    case StoryStickerKind.emoji:
    case null:
      return raw;
  }
}

/// Where tapping this sticker should navigate, or null when it is not tappable.
///
/// Emoji stickers are decorative; hashtag, place and mention stickers open the
/// dedicated result pages and profiles.
String? stickerRoute(StoryElement element) {
  final value = stickerValue(element);
  if (value.isEmpty) return null;
  switch (element.stickerKind) {
    case StoryStickerKind.hashtag:
      return searchResultPath(SearchResultKind.hashtag, normalizeHashtag(value));
    case StoryStickerKind.location:
      return searchResultPath(SearchResultKind.location, value);
    case StoryStickerKind.mention:
      return '${SparrowConstants.routeUserProfile.replaceAll(':username', Uri.encodeComponent(value))}';
    case StoryStickerKind.emoji:
    case null:
      return null;
  }
}

/// Builds the sticker element for [kind] with [value], ready to add to a story.
StoryElement storySticker(
  StoryStickerKind kind,
  String value, {
  required Size canvas,
}) {
  final trimmed = value.trim();
  final content = switch (kind) {
    StoryStickerKind.hashtag =>
      trimmed.startsWith('#') ? trimmed : '#$trimmed',
    StoryStickerKind.mention =>
      trimmed.startsWith('@') ? trimmed : '@$trimmed',
    StoryStickerKind.location => trimmed,
    StoryStickerKind.emoji => trimmed,
  };
  final element = StoryElement(
    type: StoryElementType.sticker,
    content: content,
    position: Offset.zero,
    stickerKind: kind,
  );
  element.position = stickerStartPosition(canvas, box: stickerBox(element));
  return element;
}