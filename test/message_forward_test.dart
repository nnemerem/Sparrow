import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/message_forward.dart';

Map<String, dynamic> conversation(
  String id, {
  bool isGroup = false,
  List<Map<String, dynamic>>? participants,
  String? groupName,
  String? groupAvatarUrl,
}) =>
    {
      'id': id,
      'is_group': isGroup,
      if (groupName != null) 'group_name': groupName,
      if (groupAvatarUrl != null) 'group_avatar_url': groupAvatarUrl,
      'participants': participants ??
          [
            {'user_id': 'me'},
          ],
    };

Map<String, dynamic> textMessage(String content) => {
      'content': content,
      'message_type': 'text',
    };

void main() {
  group('canForwardMessage', () {
    test('plain text is forwardable', () {
      expect(canForwardMessage(textMessage('Meet at 6')), isTrue);
    });

    test('media, blank and non-text messages are not', () {
      expect(
        canForwardMessage({
          'content': '',
          'message_type': 'image',
          'media_url': 'alice/x.jpg',
          'media_type': 'image',
        }),
        isFalse,
      );
      expect(
        canForwardMessage({
          'content': 'caption',
          'message_type': 'text',
          'media_url': 'alice/x.jpg',
        }),
        isFalse,
      );
      expect(
        canForwardMessage({
          'content': 'caption',
          'message_type': 'text',
          'media_type': 'video',
        }),
        isFalse,
      );
      expect(canForwardMessage(textMessage('   ')), isFalse);
      expect(canForwardMessage(textMessage('')), isFalse);
      expect(canForwardMessage({'message_type': 'text'}), isFalse);
      expect(canForwardMessage({'content': null, 'message_type': 'text'}), isFalse);
    });

    test('a missing message type defaults to text', () {
      expect(canForwardMessage({'content': 'hi'}), isTrue);
    });
  });

  group('forwardedLabel', () {
    test('credits the original author when known', () {
      expect(forwardedLabel(username: 'alice'), 'Forwarded from @alice');
      expect(forwardedLabel(username: '  alice  '), 'Forwarded from @alice');
    });

    test('falls back to a plain label', () {
      expect(forwardedLabel(), 'Forwarded');
      expect(forwardedLabel(username: ''), 'Forwarded');
      expect(forwardedLabel(username: '   '), 'Forwarded');
    });
  });

  group('forwardDestinationCandidates', () {
    final conversations = [
      conversation('source', participants: [
        {'user_id': 'me'},
        {'user_id': 'bob', 'profiles': {'username': 'bob', 'avatar_url': 'b.png'}},
      ]),
      conversation('direct', participants: [
        {'user_id': 'me'},
        {
          'user_id': 'cara',
          'profiles': {'username': 'cara', 'display_name': 'Cara', 'avatar_url': 'c.png'},
        },
      ]),
      conversation('group', isGroup: true, groupName: 'Studio crew', participants: [
        {'user_id': 'me'},
        {'user_id': 'cara'},
      ]),
      conversation('not-mine', participants: [
        {'user_id': 'bob'},
        {'user_id': 'cara'},
      ]),
      conversation('pending', participants: [
        {'user_id': 'me', 'request_status': 'pending'},
        {'user_id': 'dan'},
      ]),
      conversation('accepted', participants: [
        {'user_id': 'me', 'request_status': 'accepted'},
        {'user_id': 'dan', 'profiles': {'username': 'dan'}},
      ]),
      {
        'id': 'malformed',
        'is_group': false,
        'participants': 'nope',
      },
    ];

    test('lists only conversations the user can write into', () {
      final destinations = forwardDestinationCandidates(
        conversations,
        currentUserId: 'me',
        excludeConversationId: 'source',
      );
      expect(destinations.map((d) => d.id), ['direct', 'group', 'accepted']);
    });

    test('labels come from the shared conversation display name', () {
      final destinations = forwardDestinationCandidates(
        conversations,
        currentUserId: 'me',
        excludeConversationId: 'source',
      );
      expect(destinations.first.label, 'Cara');
      expect(destinations[1].label, 'Studio crew');
      expect(destinations[1].avatarUrl, isNull);
      expect(destinations.first.avatarUrl, 'c.png');
    });

    test('an empty inbox yields no destinations', () {
      expect(
        forwardDestinationCandidates([], currentUserId: 'me', excludeConversationId: 'x'),
        isEmpty,
      );
    });
  });
}