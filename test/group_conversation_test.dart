import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/group_conversation.dart';

Map<String, dynamic> member(
  String id,
  String role, {
  String? createdAt,
  String? displayName,
  String? username,
}) =>
    {
      'user_id': id,
      'member_role': role,
      if (createdAt != null) 'created_at': createdAt,
      'profiles': {
        'id': id,
        'username': username ?? id,
        'display_name': displayName,
      },
    };

void main() {
  group('group conversation display', () {
    test('prefers a trimmed group name with a neutral fallback', () {
      expect(
        groupConversationName({'group_name': '  Weekend plans  '}),
        'Weekend plans',
      );
      expect(groupConversationName({'group_name': '   '}), 'Group');
      expect(groupConversationName({}), 'Group');
      expect(groupConversationName({'group_name': 42}), 'Group');
    });

    test('reads a trimmed group avatar url', () {
      expect(
        groupConversationAvatarUrl({'group_avatar_url': ' https://cdn.example/a.png '}),
        'https://cdn.example/a.png',
      );
      expect(groupConversationAvatarUrl({'group_avatar_url': '  '}), isNull);
      expect(groupConversationAvatarUrl({}), isNull);
    });

    test('detects group conversations', () {
      expect(isGroupConversation({'is_group': true}), isTrue);
      expect(isGroupConversation({'is_group': false}), isFalse);
      expect(isGroupConversation({}), isFalse);
    });
  });

  group('roles', () {
    test('labels and ranks', () {
      expect(groupRoleLabel(groupRoleOwner), 'Owner');
      expect(groupRoleLabel(groupRoleAdmin), 'Admin');
      expect(groupRoleLabel(groupRoleMember), 'Member');
      expect(groupRoleLabel(null), 'Member');
      expect(groupRoleRank(groupRoleOwner), 0);
      expect(groupRoleRank(groupRoleAdmin), 1);
      expect(groupRoleRank(groupRoleMember), 2);
      expect(groupRoleRank('mystery'), 3);
    });

    test('finds the signed-in user role', () {
      final members = [
        member('a', groupRoleOwner),
        member('b', groupRoleAdmin),
      ];
      expect(groupActorRole(members, 'b'), groupRoleAdmin);
      expect(groupActorRole(members, 'c'), isNull);
      expect(groupActorRole(members, null), isNull);
    });

    test('orders owner, admins, members, then join time and id', () {
      final members = [
        member('d', groupRoleMember, createdAt: '2026-01-01T00:00:03Z'),
        member('c', groupRoleMember, createdAt: '2026-01-01T00:00:01Z'),
        member('b', groupRoleAdmin, createdAt: '2026-01-01T00:00:02Z'),
        member('a', groupRoleOwner, createdAt: '2026-01-01T00:00:04Z'),
      ];
      final sorted = [...members]..sort(compareGroupMembers);
      expect(sorted.map((m) => m['user_id']), ['a', 'b', 'c', 'd']);
    });

    test('breaks equal timestamps by user id and sorts missing times first', () {
      final members = [
        member('b', groupRoleMember, createdAt: '2026-01-01T00:00:00Z'),
        member('a', groupRoleMember, createdAt: '2026-01-01T00:00:00Z'),
        member('c', groupRoleMember),
      ];
      final sorted = [...members]..sort(compareGroupMembers);
      expect(sorted.map((m) => m['user_id']), ['c', 'a', 'b']);
    });
  });

  group('permissions', () {
    test('only owners and admins manage group details', () {
      expect(canManageGroupDetails(groupRoleOwner), isTrue);
      expect(canManageGroupDetails(groupRoleAdmin), isTrue);
      expect(canManageGroupDetails(groupRoleMember), isFalse);
      expect(canManageGroupDetails(null), isFalse);
    });

    test('only the owner changes roles, never the owner themselves', () {
      expect(
        canChangeGroupRole(actorRole: groupRoleOwner, targetRole: groupRoleMember),
        isTrue,
      );
      expect(
        canChangeGroupRole(actorRole: groupRoleOwner, targetRole: groupRoleAdmin),
        isTrue,
      );
      expect(
        canChangeGroupRole(actorRole: groupRoleOwner, targetRole: groupRoleOwner),
        isFalse,
      );
      expect(
        canChangeGroupRole(actorRole: groupRoleAdmin, targetRole: groupRoleMember),
        isFalse,
      );
      expect(
        canChangeGroupRole(actorRole: groupRoleMember, targetRole: groupRoleMember),
        isFalse,
      );
      expect(
        canChangeGroupRole(actorRole: null, targetRole: groupRoleMember),
        isFalse,
      );
      expect(
        canChangeGroupRole(actorRole: groupRoleOwner, targetRole: null),
        isFalse,
      );
    });

    test('removal follows the server rules', () {
      // Anyone may leave, whatever their role.
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleMember,
          targetRole: groupRoleMember,
          isSelf: true,
        ),
        isTrue,
      );
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleOwner,
          targetRole: groupRoleOwner,
          isSelf: true,
        ),
        isTrue,
      );
      // Owners remove admins and members, never another owner.
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleOwner,
          targetRole: groupRoleAdmin,
          isSelf: false,
        ),
        isTrue,
      );
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleOwner,
          targetRole: groupRoleMember,
          isSelf: false,
        ),
        isTrue,
      );
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleOwner,
          targetRole: groupRoleOwner,
          isSelf: false,
        ),
        isFalse,
      );
      // Admins remove members only.
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleAdmin,
          targetRole: groupRoleMember,
          isSelf: false,
        ),
        isTrue,
      );
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleAdmin,
          targetRole: groupRoleAdmin,
          isSelf: false,
        ),
        isFalse,
      );
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleAdmin,
          targetRole: groupRoleOwner,
          isSelf: false,
        ),
        isFalse,
      );
      // Members remove nobody but themselves.
      expect(
        canRemoveGroupMember(
          actorRole: groupRoleMember,
          targetRole: groupRoleMember,
          isSelf: false,
        ),
        isFalse,
      );
      expect(
        canRemoveGroupMember(
          actorRole: null,
          targetRole: groupRoleMember,
          isSelf: false,
        ),
        isFalse,
      );
    });
  });

  group('member display', () {
    test('display name prefers profile fields and falls back', () {
      expect(
        groupMemberDisplayName(
          member('a', groupRoleMember, displayName: ' Ada Lovelace ', username: 'ada'),
        ),
        'Ada Lovelace',
      );
      expect(
        groupMemberDisplayName(
          member('a', groupRoleMember, displayName: '  ', username: 'ada'),
        ),
        'ada',
      );
      expect(groupMemberDisplayName({'user_id': 'a', 'username': 'ada'}), 'ada');
      expect(groupMemberDisplayName({'user_id': 'a'}), 'Member');
      expect(groupMemberDisplayName({}), 'Member');
    });

    test('username and avatar helpers', () {
      expect(
        groupMemberUsername(member('a', groupRoleMember, username: 'ada')),
        'ada',
      );
      expect(groupMemberUsername({'user_id': 'a', 'username': 'ada'}), 'ada');
      expect(groupMemberUsername({'user_id': 'a'}), isNull);
      expect(
        groupMemberAvatarUrl({'profiles': {'avatar_url': ' https://cdn/a.png '}}),
        'https://cdn/a.png',
      );
      expect(groupMemberAvatarUrl({'profiles': {'avatar_url': ' '}}), isNull);
      expect(groupMemberAvatarUrl({}), isNull);
    });

    test('member count label', () {
      expect(groupMemberCountLabel(1), '1 member');
      expect(groupMemberCountLabel(0), '0 members');
      expect(groupMemberCountLabel(12), '12 members');
    });
  });
}