import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/conversation_pin.dart';

Map<String, dynamic> conversation(
  String id, {
  String? updatedAt,
  List<Map<String, dynamic>>? participants,
}) =>
    {
      'id': id,
      if (updatedAt != null) 'updated_at': updatedAt,
      'participants': participants ??
          [
            {'user_id': 'me'},
          ],
    };

void main() {
  group('participant pin state', () {
    test('reads only the signed-in user row', () {
      final chat = conversation('c1', participants: [
        {'user_id': 'other', 'pinned_at': '2026-01-01T00:00:00Z'},
        {'user_id': 'me', 'pinned_at': ' 2026-01-02T00:00:00Z '},
      ]);
      expect(participantPinnedAt(chat, 'me'), '2026-01-02T00:00:00Z');
      expect(isConversationPinned(chat, 'me'), isTrue);
      expect(isConversationPinned(chat, 'other'), isTrue);
    });

    test('missing, malformed or legacy rows are not pinned', () {
      expect(participantPinnedAt({}, 'me'), isNull);
      expect(participantPinnedAt({'participants': 'nope'}, 'me'), isNull);
      expect(participantPinnedAt(conversation('c'), 'me'), isNull);
      expect(
        participantPinnedAt(conversation('c', participants: [
          {'user_id': 'me', 'pinned_at': '   '},
        ]), 'me'),
        isNull,
      );
      expect(
        participantPinnedAt(conversation('c', participants: [
          {'user_id': 'me', 'pinned_at': 7},
        ]), 'me'),
        isNull,
      );
      expect(participantPinnedAt(conversation('c'), null), isNull);
      expect(
        participantPinnedAt(conversation('c', participants: [
          {'user_id': 'other', 'pinned_at': '2026-01-01T00:00:00Z'},
        ]), 'me'),
        isNull,
      );
    });
  });

  group('pinned-first ordering', () {
    final pinned = conversation(
      'pinned',
      updatedAt: '2026-01-01T00:00:00Z',
      participants: [
        {'user_id': 'me', 'pinned_at': '2026-01-05T00:00:00Z'},
      ],
    );
    final recent = conversation('recent', updatedAt: '2026-02-01T00:00:00Z');
    final older = conversation('older', updatedAt: '2025-01-01T00:00:00Z');
    final alsoPinned = conversation(
      'also-pinned',
      updatedAt: '2026-01-03T00:00:00Z',
      participants: [
        {'user_id': 'me', 'pinned_at': '2026-01-04T00:00:00Z'},
      ],
    );

    test('pinned chats sort ahead of newer unpinned chats', () {
      final sorted = [recent, pinned, older, alsoPinned]
        ..sort((a, b) => compareConversationsPinnedFirst(a, b, 'me'));
      expect(sorted.map((c) => c['id']), ['also-pinned', 'pinned', 'recent', 'older']);
    });

    test('another viewer keeps the plain activity order', () {
      final sorted = [recent, pinned, older, alsoPinned]
        ..sort((a, b) => compareConversationsPinnedFirst(a, b, 'someone-else'));
      expect(sorted.map((c) => c['id']), ['recent', 'also-pinned', 'pinned', 'older']);
    });

    test('ties break on conversation id and missing timestamps sort last', () {
      final a = conversation('a', updatedAt: '2026-01-01T00:00:00Z');
      final b = conversation('b', updatedAt: '2026-01-01T00:00:00Z');
      final noTime = conversation('c');
      final sorted = [b, noTime, a]
        ..sort((a, b) => compareConversationsPinnedFirst(a, b, 'me'));
      expect(sorted.map((c) => c['id']), ['a', 'b', 'c']);
    });
  });
}