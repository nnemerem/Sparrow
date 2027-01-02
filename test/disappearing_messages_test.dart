import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/disappearing_messages.dart';

void main() {
  group('labels', () {
    test('every stored timer has a label', () {
      expect(disappearingLabel(disappearingOff), 'Off');
      expect(disappearingLabel(disappearingHour), '1 hour');
      expect(disappearingLabel(disappearingDay), '24 hours');
      expect(disappearingLabel(disappearingWeek), '7 days');
    });

    test('unknown and missing timers read as off', () {
      expect(disappearingLabel(null), 'Off');
      expect(disappearingLabel(30), 'Off');
    });

    test('descriptions explain the narrowing', () {
      expect(disappearingDescription(disappearingOff), contains('stay'));
      expect(disappearingDescription(disappearingDay), contains('24 hours'));
    });

    test('only a live timer produces a header summary', () {
      expect(disappearingSummary(null), isNull);
      expect(disappearingSummary(disappearingOff), isNull);
      expect(disappearingSummary(disappearingHour), contains('1 hour'));
    });
  });

  group('validation', () {
    test('accepts exactly the four presets', () {
      expect(disappearingOptions, [0, 3600, 86400, 604800]);
      for (final option in disappearingOptions) {
        expect(isDisappearingOption(option), isTrue);
      }
      expect(isDisappearingOption(45), isFalse);
      expect(isDisappearingOption(null), isFalse);
    });
  });

  group('countdown', () {
    test('null or unparseable expiry has no label', () {
      expect(disappearingCountdown(null), isNull);
      expect(disappearingCountdown(''), isNull);
      expect(disappearingCountdown('not-a-date'), isNull);
    });

    test('an expiry in the past reads as expired', () {
      final past = DateTime.now().subtract(const Duration(minutes: 5));
      expect(disappearingCountdown(past.toIso8601String()), 'expired');
    });

    test('minutes, hours and days are chosen by remaining time', () {
      expect(
        disappearingCountdown(
          DateTime.now().add(const Duration(seconds: 30)).toIso8601String(),
        ),
        'expires in <1m',
      );
      expect(
        disappearingCountdown(
          DateTime.now().add(const Duration(minutes: 12, seconds: 30)).toIso8601String(),
        ),
        'expires in 12m',
      );
      expect(
        disappearingCountdown(
          DateTime.now().add(const Duration(hours: 5, minutes: 30)).toIso8601String(),
        ),
        'expires in 5h',
      );
      expect(
        disappearingCountdown(
          DateTime.now().add(const Duration(days: 3, hours: 12)).toIso8601String(),
        ),
        'expires in 3d',
      );
    });
  });

  group('conversation rows', () {
    test('reads the timer from a conversation row', () {
      expect(conversationDisappearSeconds(null), isNull);
      expect(conversationDisappearSeconds(const {}), isNull);
      expect(
        conversationDisappearSeconds(const {'disappear_after_seconds': 3600}),
        3600,
      );
      expect(
        conversationDisappearSeconds(const {'disappear_after_seconds': 3600.0}),
        3600,
      );
      expect(
        conversationDisappearSeconds(const {'disappear_after_seconds': null}),
        isNull,
      );
    });
  });
}