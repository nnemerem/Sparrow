/// Pure helpers for forwarding text messages between conversations.
///
/// Forwarding copies the text of a message the caller can already read into
/// other conversations they participate in (`forward_sparrow_message` in
/// `20261218000013_forwarded_messages.sql`). Media is not forwardable: private
/// media objects are scoped to the conversation that uploaded them, so a copy
/// would render as a broken message.

import 'package:sparrow/core/utils/conversation_filter.dart';
import 'package:sparrow/core/utils/message_requests.dart';

/// A conversation a message can be forwarded into.
class ForwardDestination {
  const ForwardDestination({
    required this.id,
    required this.label,
    this.avatarUrl,
  });

  final String id;
  final String label;
  final String? avatarUrl;
}

/// True when [message] is plain text the server will accept as a forward.
bool canForwardMessage(Map<String, dynamic> message) {
  final mediaUrl = message['media_url'];
  if (mediaUrl is String && mediaUrl.trim().isNotEmpty) return false;

  final mediaType = message['media_type'];
  if (mediaType is String && mediaType.trim().isNotEmpty) return false;

  final messageType = message['message_type']?.toString() ?? 'text';
  if (messageType != 'text') return false;

  final content = message['content'];
  return content is String && content.trim().isNotEmpty;
}

/// The label shown above a forwarded message.
String forwardedLabel({String? username}) {
  final name = username?.trim() ?? '';
  if (name.isEmpty) return 'Forwarded';
  return 'Forwarded from @$name';
}

/// Conversations the signed-in user can forward into: they must be a
/// participant, it cannot be the source thread, and pending message requests
/// are skipped because replying there is locked until the request is accepted.
List<ForwardDestination> forwardDestinationCandidates(
  List<Map<String, dynamic>> conversations, {
  required String currentUserId,
  required String excludeConversationId,
}) {
  final destinations = <ForwardDestination>[];
  for (final conversation in conversations) {
    final id = conversation['id']?.toString() ?? '';
    if (id.isEmpty || id == excludeConversationId) continue;

    final participants = conversation['participants'];
    var isParticipant = false;
    if (participants is List) {
      for (final participant in participants) {
        if (participant is Map && participant['user_id'] == currentUserId) {
          isParticipant = true;
          break;
        }
      }
    }
    if (!isParticipant) continue;
    if (isPendingMessageRequest(conversation, currentUserId)) continue;

    final isGroup = conversation['is_group'] == true;
    destinations.add(
      ForwardDestination(
        id: id,
        label: conversationDisplayName(conversation, currentUserId: currentUserId),
        avatarUrl: isGroup
            ? conversation['group_avatar_url']?.toString()
            : _otherParticipantAvatar(conversation, currentUserId),
      ),
    );
  }
  return destinations;
}

String? _otherParticipantAvatar(
  Map<String, dynamic> conversation,
  String currentUserId,
) {
  final participants = conversation['participants'];
  if (participants is! List) return null;
  for (final participant in participants) {
    if (participant is! Map || participant['user_id'] == currentUserId) continue;
    final profile = participant['profiles'];
    if (profile is Map) {
      final avatar = profile['avatar_url'];
      if (avatar is String && avatar.isNotEmpty) return avatar;
    }
  }
  return null;
}