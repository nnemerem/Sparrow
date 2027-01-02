import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/message_requests.dart';

Map<String, dynamic> conversation(
  String id, {
  List<Map<String, dynamic>>? participants,
}) =>
    {
      'id': id,
      'participants': participants ??
          [
            {'user_id': 'me', 'request_status': 'none'},
            {'user_id': 'other', 'request_status': 'none'},
          ],
    };

void main() {
  group('participant request status', () {
    test('reads the signed-in user row only', () {
      final chat = conversation('c1', participants: [
        {'user_id': 'other', 'request_status': 'none'},
        {'user_id': 'me', 'request_status': 'pending'},
      ]);
      expect(participantRequestStatus(chat, 'me'), requestStatusPending);
      expect(participantRequestStatus(chat, 'other'), requestStatusNone);
    });

    test('missing, malformed or legacy rows stay in the inbox', () {
      expect(participantRequestStatus({}, 'me'), requestStatusNone);
      expect(participantRequestStatus({'participants': 'nope'}, 'me'), requestStatusNone);
      expect(
        participantRequestStatus(conversation('c', participants: [
          {'user_id': 'me'},
        ]), 'me'),
        requestStatusNone,
      );
      expect(
        participantRequestStatus(conversation('c', participants: [
          {'user_id': 'me', 'request_status': '   '},
        ]), 'me'),
        requestStatusNone,
      );
      expect(
        participantRequestStatus(conversation('c', participants: [
          {'user_id': 'me', 'request_status': 7},
        ]), 'me'),
        requestStatusNone,
      );
      expect(participantRequestStatus(conversation('c'), null), requestStatusNone);
      expect(
        participantRequestStatus(conversation('c', participants: [
          {'user_id': 'someone-else', 'request_status': 'pending'},
        ]), 'me'),
        requestStatusNone,
      );
    });

    test('trims stored status values', () {
      expect(
        participantRequestStatus(conversation('c', participants: [
          {'user_id': 'me', 'request_status': ' pending '},
        ]), 'me'),
        requestStatusPending,
      );
    });
  });

  group('inbox and request partitioning', () {
    final conversations = [
      conversation('inbox', participants: [
        {'user_id': 'me', 'request_status': 'none'},
      ]),
      conversation('request-1', participants: [
        {'user_id': 'me', 'request_status': 'pending'},
      ]),
      conversation('accepted', participants: [
        {'user_id': 'me', 'request_status': 'accepted'},
      ]),
      conversation('request-2', participants: [
        {'user_id': 'me', 'request_status': 'pending'},
      ]),
      conversation('legacy'),
    ];

    test('pending requests are separated from the inbox', () {
      expect(
        pendingMessageRequests(conversations, 'me').map((c) => c['id']),
        ['request-1', 'request-2'],
      );
      expect(
        inboxConversations(conversations, 'me').map((c) => c['id']),
        ['inbox', 'accepted', 'legacy'],
      );
    });

    test('a signed-out viewer sees no requests', () {
      expect(pendingMessageRequests(conversations, null), isEmpty);
      expect(inboxConversations(conversations, null), hasLength(5));
    });

    test('isPendingMessageRequest matches the partition', () {
      expect(isPendingMessageRequest(conversations[1], 'me'), isTrue);
      expect(isPendingMessageRequest(conversations[0], 'me'), isFalse);
      expect(isPendingMessageRequest(conversations[2], 'me'), isFalse);
    });
  });
}