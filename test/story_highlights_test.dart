import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/story_highlights.dart';

Map<String, dynamic> highlight({
  String? id,
  String? title,
  String? ownerId,
  String? coverStoryId,
  Map<String, dynamic>? cover,
}) =>
    {
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (ownerId != null) 'user_id': ownerId,
      if (coverStoryId != null) 'cover_story_id': coverStoryId,
      if (cover != null) 'cover': cover,
    };

void main() {
  group('highlight metadata', () {
    test('titles are trimmed and blanks are null', () {
      expect(highlightTitle(highlight(title: '  Studio days  ')), 'Studio days');
      expect(highlightTitle(highlight(title: '   ')), isNull);
      expect(highlightTitle(highlight()), isNull);
    });

    test('cover story id comes from the column or the embedded cover', () {
      expect(highlightCoverStoryId(highlight(coverStoryId: 's1')), 's1');
      expect(highlightCoverStoryId(highlight(cover: {'id': 's2'})), 's2');
      expect(highlightCoverStoryId(highlight()), isNull);
    });

    test('cover url prefers the embedded thumbnail, then media, then a flat url', () {
      expect(
        highlightCoverUrl(highlight(cover: {'thumbnail_url': 't.jpg', 'media_url': 'm.jpg'})),
        't.jpg',
      );
      expect(highlightCoverUrl(highlight(cover: {'media_url': 'm.jpg'})), 'm.jpg');
      expect(
        highlightCoverUrl({
          'cover_url': 'flat.jpg',
          'cover': {'media_url': ''},
        }),
        'flat.jpg',
      );
      expect(highlightCoverUrl(highlight()), isNull);
    });

    test('only the owner can manage a highlight', () {
      final mine = highlight(ownerId: 'me');
      expect(canManageHighlight(mine, 'me'), isTrue);
      expect(canManageHighlight(mine, 'someone'), isFalse);
      expect(canManageHighlight(mine, null), isFalse);
    });
  });

  group('orderedHighlightStories', () {
    test('sorts join rows by position and unwraps the story', () {
      final rows = [
        {'position': 2, 'story': {'id': 'c'}},
        {'position': 0, 'story': {'id': 'a'}},
        {'position': 1, 'story': {'id': 'b'}},
      ];
      expect(orderedHighlightStories(rows).map((story) => story['id']), ['a', 'b', 'c']);
    });

    test('accepts flat story rows and breaks ties by id', () {
      final rows = [
        {'id': 'b', 'position': 1},
        {'id': 'a', 'position': 1},
        {'id': 'c'},
      ];
      expect(orderedHighlightStories(rows).map((story) => story['id']), ['c', 'a', 'b']);
    });

    test('skips rows without a usable story id', () {
      final rows = [
        {'position': 0, 'story': {'id': ''}},
        {'position': 1},
        'nope',
        null,
        {'position': 2, 'story': {'id': 'ok'}},
      ];
      expect(orderedHighlightStories(rows).map((story) => story['id']), ['ok']);
    });
  });

  test('story count label pluralises', () {
    expect(highlightStoryCountLabel(0), '0 stories');
    expect(highlightStoryCountLabel(1), '1 story');
    expect(highlightStoryCountLabel(3), '3 stories');
  });

  test('client ceilings match the database rules', () {
    expect(maxHighlightTitleLength, 40);
    expect(maxHighlightStories, 200);
    expect(maxHighlightsPerAccount, 50);
  });
}