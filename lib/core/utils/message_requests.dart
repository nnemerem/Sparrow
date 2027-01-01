/// Pure helpers for direct message requests.
///
/// A direct conversation is a pending request for the signed-in user when
/// their own `conversation_participants` row has `request_status = 'pending'`.
/// The status is written by the database trigger/RPCs in
/// `20261218000011_message_requests.sql`; these helpers only read the embedded
/// participant rows so the DMs list and chat can split inbox from requests.

const String requestStatusNone = 'none';
const String requestStatusPending = 'pending';
const String requestStatusAccepted = 'accepted';

typedef ConversationMap = Map<String, dynamic>;

/// The signed-in user's request state for [conversation]. Rows without a
/// readable participant entry (legacy data, malformed payloads) count as
/// `none` so they stay in the inbox.
String participantRequestStatus(
  ConversationMap conversation,
  String? currentUserId,
) {
  if (currentUserId == null) return requestStatusNone;
  final participants = conversation['participants'];
  if (participants is! List) return requestStatusNone;
  for (final participant in participants) {
    if (participant is! Map || participant['user_id'] != currentUserId) {
      continue;
    }
    final status = participant['request_status'];
    if (status is String && status.trim().isNotEmpty) {
      return status.trim();
    }
    return requestStatusNone;
  }
  return requestStatusNone;
}

bool isPendingMessageRequest(
  ConversationMap conversation,
  String? currentUserId,
) =>
    participantRequestStatus(conversation, currentUserId) ==
    requestStatusPending;

/// Everything except the viewer's pending requests.
List<ConversationMap> inboxConversations(
  List<ConversationMap> conversations,
  String? currentUserId,
) =>
    conversations
        .where((conversation) => !isPendingMessageRequest(conversation, currentUserId))
        .toList();

/// The viewer's pending requests, in the order supplied (newest first from the
/// conversations query).
List<ConversationMap> pendingMessageRequests(
  List<ConversationMap> conversations,
  String? currentUserId,
) =>
    conversations
        .where((conversation) => isPendingMessageRequest(conversation, currentUserId))
        .toList();