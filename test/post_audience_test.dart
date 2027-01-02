import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/post_audience.dart';

void main() {
  group('labels and descriptions', () {
    test('every audience has a label and a one-line explanation', () {
      expect(postAudienceLabel(postAudiencePublic), 'Public');
      expect(postAudienceLabel(postAudienceFollowers), 'Followers');
      expect(postAudienceLabel(postAudienceCloseFriends), 'Close friends');
      expect(postAudienceLabel(null), 'Public', reason: 'legacy rows read as public');
      expect(postAudienceLabel('nonsense'), 'Public');
    });

    test('descriptions explain the narrowing', () {
      expect(postAudienceDescription(postAudiencePublic), contains('profile'));
      expect(postAudienceDescription(postAudienceFollowers), contains('follow'));
      expect(postAudienceDescription(postAudienceCloseFriends), contains('close friends'));
    });
  });

  group('badges', () {
    test('only narrowed audiences get a badge', () {
      expect(postAudienceBadge(postAudiencePublic), isNull);
      expect(postAudienceBadge(null), isNull);
      expect(postAudienceBadge('unknown'), isNull);
      expect(postAudienceBadge(postAudienceFollowers), 'Followers');
      expect(postAudienceBadge(postAudienceCloseFriends), 'Close friends');
    });
  });

  group('validation', () {
    test('accepts exactly the three stored values', () {
      expect(postAudienceOptions, ['public', 'followers', 'close_friends']);
      for (final option in postAudienceOptions) {
        expect(isPostAudience(option), isTrue);
      }
      expect(isPostAudience(''), isFalse);
      expect(isPostAudience('Public'), isFalse, reason: 'labels are not stored values');
      expect(isPostAudience(null), isFalse);
    });
  });
}