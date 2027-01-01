/// Pure helpers for group conversation roles, ordering, display and
/// permissions. Kept free of Flutter and Supabase imports so the rules can be
/// unit-tested and shared by the DMs list, chat screen and group info sheet.

const String groupRoleOwner = 'owner';
const String groupRoleAdmin = 'admin';
const String groupRoleMember = 'member';

typedef GroupMemberMap = Map<String, dynamic>;
typedef GroupConversationMap = Map<String, dynamic>;

bool isGroupConversation(GroupConversationMap conversation) =>
    conversation['is_group'] == true;

/// Trimmed group name, or a neutral fallback for rows without one.
String groupConversationName(GroupConversationMap conversation) {
  final raw = conversation['group_name'];
  if (raw is String && raw.trim().isNotEmpty) return raw.trim();
  return 'Group';
}

String? groupConversationAvatarUrl(GroupConversationMap conversation) {
  final raw = conversation['group_avatar_url'];
  if (raw is String && raw.trim().isNotEmpty) return raw.trim();
  return null;
}

String groupRoleLabel(String? role) {
  if (role == groupRoleOwner) return 'Owner';
  if (role == groupRoleAdmin) return 'Admin';
  return 'Member';
}

/// Lower rank sorts first: owner, admin, member, unknown.
int groupRoleRank(String? role) {
  if (role == groupRoleOwner) return 0;
  if (role == groupRoleAdmin) return 1;
  if (role == groupRoleMember) return 2;
  return 3;
}

/// Stable member ordering for the group info sheet: owner first, then admins,
/// then members, then join time and user id so reloads never reshuffle.
int compareGroupMembers(GroupMemberMap a, GroupMemberMap b) {
  final rank = groupRoleRank(a['member_role'] as String?)
      .compareTo(groupRoleRank(b['member_role'] as String?));
  if (rank != 0) return rank;

  final aTime = DateTime.tryParse(a['created_at']?.toString() ?? '');
  final bTime = DateTime.tryParse(b['created_at']?.toString() ?? '');
  final time = (aTime ?? DateTime.fromMillisecondsSinceEpoch(0))
      .compareTo(bTime ?? DateTime.fromMillisecondsSinceEpoch(0));
  if (time != 0) return time;

  return (a['user_id']?.toString() ?? '')
      .compareTo(b['user_id']?.toString() ?? '');
}

/// The signed-in user's role in the group, or null when they are not a member.
String? groupActorRole(
  List<GroupMemberMap> members,
  String? currentUserId,
) {
  if (currentUserId == null) return null;
  for (final member in members) {
    if (member['user_id'] == currentUserId) {
      return member['member_role'] as String?;
    }
  }
  return null;
}

/// Owners and admins may rename the group or change its avatar.
bool canManageGroupDetails(String? actorRole) =>
    actorRole == groupRoleOwner || actorRole == groupRoleAdmin;

/// Only the owner may promote or demote, and never the owner themselves.
bool canChangeGroupRole({
  required String? actorRole,
  required String? targetRole,
}) =>
    actorRole == groupRoleOwner &&
    targetRole != null &&
    targetRole != groupRoleOwner;

/// Owners may remove admins and members, admins may remove members, and every
/// participant may remove themselves to leave the group.
bool canRemoveGroupMember({
  required String? actorRole,
  required String? targetRole,
  required bool isSelf,
}) {
  if (isSelf) return true;
  if (actorRole == groupRoleOwner) return targetRole != groupRoleOwner;
  if (actorRole == groupRoleAdmin) return targetRole == groupRoleMember;
  return false;
}

String groupMemberDisplayName(GroupMemberMap member) {
  final profile = member['profiles'];
  if (profile is Map) {
    final displayName = profile['display_name'];
    if (displayName is String && displayName.trim().isNotEmpty) {
      return displayName.trim();
    }
    final username = profile['username'];
    if (username is String && username.trim().isNotEmpty) {
      return username.trim();
    }
  }
  final username = member['username'];
  if (username is String && username.trim().isNotEmpty) return username.trim();
  return 'Member';
}

String? groupMemberUsername(GroupMemberMap member) {
  final profile = member['profiles'];
  if (profile is Map) {
    final username = profile['username'];
    if (username is String && username.trim().isNotEmpty) {
      return username.trim();
    }
  }
  final username = member['username'];
  if (username is String && username.trim().isNotEmpty) return username.trim();
  return null;
}

String? groupMemberAvatarUrl(GroupMemberMap member) {
  final profile = member['profiles'];
  if (profile is Map) {
    final avatar = profile['avatar_url'];
    if (avatar is String && avatar.trim().isNotEmpty) return avatar.trim();
  }
  return null;
}

String groupMemberCountLabel(int count) => count == 1 ? '1 member' : '$count members';