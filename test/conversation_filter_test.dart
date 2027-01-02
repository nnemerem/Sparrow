import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/conversation_filter.dart';

void main() {
  final conversations = <Map<String, dynamic>>[
    {
      'id': 'c1',
      'participants': [
        {'user_id': 'me', 'profiles': {'username': 'me'}},
        {'user_id': 'u1', 'profiles': {'username': 'Mira', 'display_name': 'Mira Khan'}},
      ],
      'last_message': [
        {'content': 'older note', 'created_at': '2026-01-01T10:00:00Z'},
        {'content': 'Meet at the park', 'created_at': '2026-01-02T10:00:00Z'},
      ],
    },
    {
      'id': 'c2',
      'participants': [
        {'user_id': 'me'},
        {'user_id': 'u2', 'profiles': {'username': 'Tunde'}},
      ],
      'last_message': {'content': 'Hello there'},
    },
  ];

  test('searches display name and latest message case-insensitively', () {
    expect(
      filterConversations(conversations, currentUserId: 'me', query: 'MIRA'),
      hasLength(1),
    );
    expect(
      filterConversations(conversations, currentUserId: 'me', query: 'park').single['id'],
      'c1',
    );
    expect(
      filterConversations(conversations, currentUserId: 'me', query: 'older note'),
      isEmpty,
    );
  });

  test('unread filter composes with search', () {
    final filtered = filterConversations(
      conversations,
      currentUserId: 'me',
      query: 'park',
      unreadOnly: true,
      unreadConversationIds: {'c1'},
    );
    expect(filtered.map((item) => item['id']), ['c1']);
    expect(
      filterConversations(
        conversations,
        currentUserId: 'me',
        unreadOnly: true,
        unreadConversationIds: {},
      ),
      isEmpty,
    );
  });

  test('supports missing and malformed participant data', () {
    expect(conversationDisplayName({}, currentUserId: 'me'), 'Unknown');
    expect(
      filterConversations([{'id': 'empty'}], currentUserId: 'me', query: 'nope'),
      isEmpty,
    );
  });

  test('uses the group name for group conversations', () {
    final group = {
      'id': 'g1',
      'is_group': true,
      'group_name': '  Weekend plans  ',
      'participants': [
        {'user_id': 'me', 'profiles': {'username': 'me'}},
        {
          'user_id': 'u1',
          'profiles': {'username': 'mira', 'display_name': 'Mira Khan'},
        },
      ],
    };
    expect(conversationDisplayName(group, currentUserId: 'me'), 'Weekend plans');
    expect(
      filterConversations([group], currentUserId: 'me', query: 'WEEKEND')
          .single['id'],
      'g1',
    );
    // A blank group name falls back to the other participant.
    expect(
      conversationDisplayName({...group, 'group_name': '   '}, currentUserId: 'me'),
      'Mira Khan',
    );
    // A nameless group with no readable participants is still Unknown.
    expect(
      conversationDisplayName(
        {'id': 'g2', 'is_group': true, 'participants': <dynamic>[]},
        currentUserId: 'me',
      ),
      'Unknown',
    );
  });
}
