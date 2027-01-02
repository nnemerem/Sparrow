import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/story_mentions.dart';

void main() {
  group('mention parsing', () {
    test('finds usernames in order', () {
      expect(
        storyMentionUsernames('hey @bob and @alice, see this'),
        ['bob', 'alice'],
      );
    });

    test('deduplicates case-insensitively, keeping the first spelling', () {
      expect(storyMentionUsernames('@Bob and @bob again'), ['Bob']);
    });

    test('ignores a caption without mentions', () {
      expect(storyMentionUsernames('no tags here'), isEmpty);
      expect(storyMentionUsernames(''), isEmpty);
      expect(storyMentionUsernames('email me at a@b.com'), isEmpty);
      expect(storyMentionUsernames('word@media'), isEmpty);
    });

    test('supports underscores and digits', () {
      expect(storyMentionUsernames('@user_1 and @a2'), ['user_1', 'a2']);
    });
  });

  group('segments', () {
    test('splits plain text from mentions', () {
      final segments = storyMentionSegments('hi @bob!');
      expect(segments.length, 3);
      expect(segments[0].isMention, isFalse);
      expect(segments[0].text, 'hi ');
      expect(segments[1].isMention, isTrue);
      expect(segments[1].text, '@bob');
      expect(segments[1].username, 'bob');
      expect(segments[2].text, '!');
    });

    test('a caption that is only a mention yields one segment', () {
      final segments = storyMentionSegments('@alice');
      expect(segments.length, 1);
      expect(segments.single.username, 'alice');
    });

    test('a blank caption yields no segments', () {
      expect(storyMentionSegments(''), isEmpty);
      expect(storyMentionSegments('   '), isEmpty);
    });
  });

  group('labels', () {
    test('hasStoryMentions agrees with the parser', () {
      expect(hasStoryMentions('with @bob'), isTrue);
      expect(hasStoryMentions('without'), isFalse);
    });

    test('count labels are pluralised', () {
      expect(storyMentionCountLabel(0), 'No mentions');
      expect(storyMentionCountLabel(1), '1 person mentioned');
      expect(storyMentionCountLabel(4), '4 people mentioned');
    });

    test('the ceiling matches the database trigger', () {
      expect(maxStoryMentions, 20);
    });
  });
}