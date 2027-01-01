/// Pure helpers for per-viewer pinned conversations.
///
/// `conversation_participants.pinned_at` records when the signed-in user
/// pinned a conversation (see `20261218000012_pinned_conversations.sql`).
/// These helpers read the embedded participant rows so the DMs list can sort
/// and label pinned chats without any extra query.

typedef ConversationMap = Map<String, dynamic>;

/// The signed-in user's pin timestamp for [conversation], or null when the
/// conversation is not pinned for them (including legacy/malformed rows).
String? participantPinnedAt(ConversationMap conversation, String? currentUserId) {
  if (currentUserId == null) return null;
  final participants = conversation['participants'];
  if (participants is! List) return null;
  for (final participant in participants) {
    if (participant is! Map || participant['user_id'] != currentUserId) {
      continue;
    }
    final pinnedAt = participant['pinned_at'];
    if (pinnedAt is String && pinnedAt.trim().isNotEmpty) {
      return pinnedAt.trim();
    }
    return null;
  }
  return null;
}

bool isConversationPinned(ConversationMap conversation, String? currentUserId) =>
    participantPinnedAt(conversation, currentUserId) != null;

DateTime _updatedAt(ConversationMap conversation) =>
    DateTime.tryParse(conversation['updated_at']?.toString() ?? '') ??
    DateTime.fromMillisecondsSinceEpoch(0);

/// Pinned conversations first, then newest activity, with the conversation id
/// as a deterministic tie-break so reloads never reshuffle.
int compareConversationsPinnedFirst(
  ConversationMap a,
  ConversationMap b,
  String? currentUserId,
) {
  final aPinned = isConversationPinned(a, currentUserId);
  final bPinned = isConversationPinned(b, currentUserId);
  if (aPinned != bPinned) return aPinned ? -1 : 1;

  final byActivity = _updatedAt(b).compareTo(_updatedAt(a));
  if (byActivity != 0) return byActivity;

  return (a['id']?.toString() ?? '').compareTo(b['id']?.toString() ?? '');
}