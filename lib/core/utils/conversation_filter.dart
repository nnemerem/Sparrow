import 'package:sparrow/core/utils/group_conversation.dart';

typedef ConversationMap = Map<String, dynamic>;

String conversationDisplayName(
  ConversationMap conversation, {
  required String? currentUserId,
}) {
  // Groups are named by the group, not by whichever member happens to be
  // listed first.
  if (isGroupConversation(conversation)) {
    final groupName = conversation['group_name'];
    if (groupName is String && groupName.trim().isNotEmpty) {
      return groupName.trim();
    }
  }
  final participants = conversation['participants'];
  if (participants is! List) return 'Unknown';
  for (final participant in participants) {
    if (participant is! Map || participant['user_id'] == currentUserId) continue;
    final profile = participant['profiles'];
    if (profile is! Map) continue;
    final name = profile['display_name'] ?? profile['username'];
    if (name is String && name.trim().isNotEmpty) return name.trim();
  }
  return 'Unknown';
}

ConversationMap? latestConversationMessage(ConversationMap conversation) {
  final raw = conversation['last_message'];
  if (raw is Map<String, dynamic>) return raw;
  if (raw is! List) return null;
  final messages = raw.whereType<Map>().toList();
  if (messages.isEmpty) return null;
  messages.sort((a, b) {
    final first = DateTime.tryParse(a['created_at']?.toString() ?? '');
    final second = DateTime.tryParse(b['created_at']?.toString() ?? '');
    return (second ?? DateTime.fromMillisecondsSinceEpoch(0))
        .compareTo(first ?? DateTime.fromMillisecondsSinceEpoch(0));
  });
  return Map<String, dynamic>.from(messages.first);
}

List<ConversationMap> filterConversations(
  List<ConversationMap> conversations, {
  required String? currentUserId,
  String query = '',
  bool unreadOnly = false,
  Set<String> unreadConversationIds = const {},
}) {
  final normalizedQuery = query.trim().toLowerCase();
  return conversations.where((conversation) {
    final id = conversation['id']?.toString();
    if (unreadOnly && (id == null || !unreadConversationIds.contains(id))) {
      return false;
    }
    if (normalizedQuery.isEmpty) return true;
    final name = conversationDisplayName(
      conversation,
      currentUserId: currentUserId,
    );
    final message = latestConversationMessage(conversation)?['content'];
    return '$name ${message is String ? message : ''}'
        .toLowerCase()
        .contains(normalizedQuery);
  }).toList();
}
