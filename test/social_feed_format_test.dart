import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/social_feed_format.dart';

void main() {
  group('captionPreviewForFeed', () {
    test('leaves short single-line captions unchanged', () {
      const caption = 'A quiet morning in Kano';
      expect(captionPreviewForFeed(caption), caption);
      expect(captionExceedsFeedPreview(caption), isFalse);
    });

    test('leaves captions with up to two explicit lines unchanged', () {
      const caption = 'First line\nSecond line';
      expect(captionPreviewForFeed(caption), caption);
      expect(captionExceedsFeedPreview(caption), isFalse);
    });

    test('collapses captions with more than two explicit lines', () {
      const caption = 'First line\nSecond line\nThird line\nFourth line';
      expect(captionPreviewForFeed(caption), 'First line\nSecond line');
      expect(captionExceedsFeedPreview(caption), isTrue);
    });

    test('truncates long captions at a word boundary', () {
      const caption =
          'A wonderful slow morning with good coffee, fresh bread, and enough time to watch the city wake up around us while neighbors greet each other and the streets slowly fill with life';
      final preview = captionPreviewForFeed(caption);
      expect(preview.length, lessThanOrEqualTo(120));
      expect(preview.length, lessThan(caption.length));
      expect(caption.startsWith(preview), isTrue);
      expect(preview.endsWith(' '), isFalse);
      expect(caption[preview.length], ' ');
      expect(captionExceedsFeedPreview(caption), isTrue);
    });

    test('supports a custom character limit', () {
      expect(captionPreviewForFeed('one two three four', maxLength: 10), 'one two');
    });

    test('a non-positive limit disables character truncation', () {
      final caption = List.filled(40, 'Long').join(' ');
      expect(caption.length, greaterThan(120));
      expect(captionPreviewForFeed(caption, maxLength: 0), caption);
    });
  });

  group('formatSocialCount', () {
    test('leaves small counts unchanged', () {
      expect(formatSocialCount(0), '0');
      expect(formatSocialCount(1), '1');
      expect(formatSocialCount(999), '999');
    });

    test('formats thousands without a trailing decimal zero', () {
      expect(formatSocialCount(1000), '1K');
      expect(formatSocialCount(1100), '1.1K');
      expect(formatSocialCount(12500), '12.5K');
    });

    test('formats millions and billions', () {
      expect(formatSocialCount(1000000), '1M');
      expect(formatSocialCount(1200000), '1.2M');
      expect(formatSocialCount(2500000000), '2.5B');
    });

    test('promotes rounded values at suffix boundaries', () {
      expect(formatSocialCount(999999), '1M');
      expect(formatSocialCount(999999999), '1B');
    });
  });
}
