import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/caption_links.dart';

void main() {
  group('captionSegments', () {
    test('splits plain text from a hashtag', () {
      final segments = captionSegments('hello #sunset world');
      expect(segments.length, 3);
      expect(segments[0].kind, CaptionSegmentKind.text);
      expect(segments[0].text, 'hello ');
      expect(segments[1].kind, CaptionSegmentKind.hashtag);
      expect(segments[1].value, 'sunset');
      expect(segments[2].text, ' world');
    });

    test('splits mentions from text', () {
      final segments = captionSegments('thanks @ada and @bob!');
      final kinds =
          segments.map((segment) => segment.kind).toList(growable: false);
      expect(kinds, [
        CaptionSegmentKind.text,
        CaptionSegmentKind.mention,
        CaptionSegmentKind.text,
        CaptionSegmentKind.mention,
        CaptionSegmentKind.text,
      ]);
      expect(segments[1].value, 'ada');
      expect(segments[3].value, 'bob');
      expect(segments.last.text, '!');
    });

    test('reproduces the caption exactly', () {
      const caption = 'sunset #sunset at @kano_beach with a@b.com and a.b@c';
      final rebuilt = captionSegments(caption)
          .map((segment) => segment.text)
          .join();
      expect(rebuilt, caption);
    });

    test('keeps emails and dotted addresses plain', () {
      final segments = captionSegments('mail a@b.com or a.b@c now');
      expect(
        segments.where((segment) => segment.kind != CaptionSegmentKind.text),
        isEmpty,
      );
    });

    test('keeps embedded hashes plain', () {
      expect(
        captionSegments('C# and ##tag and a#b')
            .where((segment) => segment.kind == CaptionSegmentKind.hashtag),
        isEmpty,
      );
    });

    test('finds a hashtag that starts the caption', () {
      final segments = captionSegments('#sunset');
      expect(segments.single.kind, CaptionSegmentKind.hashtag);
      expect(segments.single.value, 'sunset');
    });

    test('empty captions produce no segments', () {
      expect(captionSegments(''), isEmpty);
    });

    test('supports underscores and digits in tokens', () {
      final segments = captionSegments('#sun_set2 @user_1');
      expect(segments[0].value, 'sun_set2');
      expect(segments[2].value, 'user_1');
    });
  });

  group('captionHashtags', () {
    test('deduplicates while preserving the first spelling', () {
      expect(captionHashtags('#Sunset then #sunset again'), ['Sunset', 'sunset']);
      expect(captionHashtags('#sunset #sunset'), ['sunset']);
    });

    test('ignores mentions', () {
      expect(captionHashtags('hi @ada'), isEmpty);
    });
  });

  group('captionMentions', () {
    test('lowercases and deduplicates usernames', () {
      expect(captionMentions('@Ada and @ada and @BOB'), ['ada', 'bob']);
    });

    test('ignores hashtags and plain text', () {
      expect(captionMentions('#sunset nothing'), isEmpty);
    });
  });
}