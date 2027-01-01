import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/activity_status.dart';

void main() {
  final now = DateTime.utc(2026, 6, 15, 12, 0, 0);
  String isoAgo(Duration delta) =>
      now.subtract(delta).toIso8601String();

  group('activityLabel', () {
    test('recent activity reads as active now', () {
      expect(activityLabel(isoAgo(const Duration(seconds: 1)), now: now), 'Active now');
      expect(activityLabel(isoAgo(const Duration(minutes: 4)), now: now), 'Active now');
      expect(activityLabel(isoAgo(const Duration(minutes: 5)), now: now), 'Active now');
    });

    test('minutes, hours, yesterday and days', () {
      expect(activityLabel(isoAgo(const Duration(minutes: 6)), now: now), 'Active 6m ago');
      expect(activityLabel(isoAgo(const Duration(minutes: 59)), now: now), 'Active 59m ago');
      expect(activityLabel(isoAgo(const Duration(hours: 1)), now: now), 'Active 1h ago');
      expect(activityLabel(isoAgo(const Duration(hours: 23)), now: now), 'Active 23h ago');
      expect(activityLabel(isoAgo(const Duration(hours: 25)), now: now), 'Active yesterday');
      expect(activityLabel(isoAgo(const Duration(days: 2)), now: now), 'Active 2d ago');
      expect(activityLabel(isoAgo(const Duration(days: 40)), now: now), 'Active 40d ago');
    });

    test('hidden, missing and malformed timestamps produce no label', () {
      expect(activityLabel(null, now: now), isNull);
      expect(activityLabel('', now: now), isNull);
      expect(activityLabel('   ', now: now), isNull);
      expect(activityLabel('not-a-date', now: now), isNull);
    });

    test('a future timestamp is treated as active now, not a negative age', () {
      expect(activityLabel(isoAgo(const Duration(minutes: -30)), now: now), 'Active now');
    });

    test('works without an explicit clock', () {
      expect(activityLabel(DateTime.now().toIso8601String()), 'Active now');
    });
  });

  group('activityByUser', () {
    test('indexes rows by user id and skips malformed ones', () {
      final index = activityByUser([
        {'user_id': 'a', 'last_seen': '2026-06-15T11:55:00Z'},
        {'user_id': 'b', 'last_seen': '2026-06-15T09:00:00Z', 'show_activity': true},
        {'user_id': '', 'last_seen': '2026-06-15T09:00:00Z'},
        {'user_id': 'c', 'last_seen': null},
        {'user_id': 'd'},
        'nope',
        null,
      ]);
      expect(index, {
        'a': '2026-06-15T11:55:00Z',
        'b': '2026-06-15T09:00:00Z',
      });
    });

    test('an empty response indexes to nothing', () {
      expect(activityByUser(const []), isEmpty);
    });
  });
}