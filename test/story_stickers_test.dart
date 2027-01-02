import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/models/story_element.dart';
import 'package:sparrow/core/utils/story_stickers.dart';

void main() {
  const canvas = Size(390, 844);

  group('sticker element serialization', () {
    test('round-trips every tray sticker kind', () {
      for (final kind in StoryStickerKind.values) {
        final element = storySticker(kind, 'sunset', canvas: canvas);
        final restored = StoryElement.fromJson(element.toJson());
        expect(restored.stickerKind, kind);
        expect(restored.type, StoryElementType.sticker);
        expect(restored.content, element.content);
        expect(restored.position.dx, closeTo(element.position.dx, 0.001));
        expect(restored.position.dy, closeTo(element.position.dy, 0.001));
      }
    });

    test('normalizes sigils for hashtag and mention stickers', () {
      expect(
        storySticker(StoryStickerKind.hashtag, '#Sunset', canvas: canvas).content,
        '#Sunset',
      );
      expect(
        storySticker(StoryStickerKind.hashtag, 'Sunset', canvas: canvas).content,
        '#Sunset',
      );
      expect(
        storySticker(StoryStickerKind.mention, '@ada', canvas: canvas).content,
        '@ada',
      );
      expect(
        storySticker(StoryStickerKind.mention, 'ada', canvas: canvas).content,
        '@ada',
      );
      expect(
        storySticker(StoryStickerKind.location, ' Kano ', canvas: canvas).content,
        'Kano',
      );
    });

    test('older elements without stickerKind still parse', () {
      final legacy = StoryElement.fromJson({
        'type': 'text',
        'content': 'hello',
        'position': {'x': 10.0, 'y': 20.0},
      });
      expect(legacy.stickerKind, isNull);
      expect(legacy.isTraySticker, isFalse);
      expect(legacy.content, 'hello');
    });

    test('unknown sticker kinds degrade to plain text', () {
      expect(stickerKindFromName('confetti'), isNull);
      expect(stickerKindFromName(null), isNull);
      expect(stickerKindFromName(7), isNull);
      expect(stickerKindFromName('emoji'), StoryStickerKind.emoji);
    });

    test('poll and question stickers keep their payload', () {
      final poll = StoryElement.fromJson({
        'type': 'sticker',
        'content': 'Best?',
        'position': {'x': 0.0, 'y': 0.0},
        'poll': {'question': 'Best?', 'options': ['a', 'b'], 'voterIds': []},
      });
      expect(poll.poll?.options, ['a', 'b']);
      expect(poll.stickerKind, isNull);
    });
  });

  group('placement', () {
    test('starts centered on the canvas', () {
      final element = storySticker(StoryStickerKind.hashtag, '#sunset', canvas: canvas);
      final box = stickerBox(element);
      expect(element.position.dx, closeTo((canvas.width - box.width) / 2, 0.001));
      expect(element.position.dy, closeTo((canvas.height - box.height) / 2, 0.001));
    });

    test('emoji stickers use their own box size', () {
      final emoji = storySticker(StoryStickerKind.emoji, '🔥', canvas: canvas);
      expect(stickerBox(emoji), storyStickerEmojiBox);
      expect(emoji.position.dx, closeTo((canvas.width - 72) / 2, 0.001));
    });

    test('clamps drags that leave the canvas', () {
      final clamped = clampStickerPosition(
        const Offset(-40, 5000),
        canvas,
        box: storyStickerChipSize,
      );
      expect(clamped.dx, 0);
      expect(clamped.dy, canvas.height - storyStickerChipSize.height);
    });

    test('leaves in-bounds positions untouched', () {
      const position = Offset(20, 40);
      expect(
        clampStickerPosition(position, canvas, box: storyStickerChipSize),
        position,
      );
    });
  });

  group('sticker routes', () {
    test('hashtags open the hashtag result page', () {
      final element = storySticker(StoryStickerKind.hashtag, '#Sunset', canvas: canvas);
      expect(stickerRoute(element), '/search/hashtag/sunset');
    });

    test('places open the location result page', () {
      final element = storySticker(StoryStickerKind.location, 'Kano City Mall', canvas: canvas);
      expect(stickerRoute(element), '/search/location/Kano%20City%20Mall');
    });

    test('mentions open the mentioned profile', () {
      final element = storySticker(StoryStickerKind.mention, '@Ada', canvas: canvas);
      expect(stickerRoute(element), '/user/ada');
    });

    test('emoji stickers and empty chips are not tappable', () {
      final emoji = storySticker(StoryStickerKind.emoji, '🔥', canvas: canvas);
      expect(stickerRoute(emoji), isNull);
      final blank = storySticker(StoryStickerKind.hashtag, '#', canvas: canvas);
      expect(stickerRoute(blank), isNull);
    });
  });

  group('emoji tray', () {
    test('offers a unique, non-empty set', () {
      expect(storyStickerEmoji.length, greaterThanOrEqualTo(40));
      expect(storyStickerEmoji.toSet().length, storyStickerEmoji.length);
      for (final glyph in storyStickerEmoji) {
        expect(glyph.trim(), isNotEmpty);
      }
    });
  });
}