import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/group_conversation.dart';
import 'package:sparrow/presentation/components/group_info_sheet.dart';

Map<String, dynamic> member(
  String id,
  String role, {
  String? displayName,
  String createdAt = '2026-01-01T00:00:00Z',
}) =>
    {
      'user_id': id,
      'member_role': role,
      'created_at': createdAt,
      'profiles': {'id': id, 'username': id, 'display_name': displayName},
    };

Future<void> pumpList(
  WidgetTester tester, {
  required List<Map<String, dynamic>> members,
  required String? currentUserId,
  required String? actorRole,
  void Function(Map<String, dynamic> member, String role)? onSetRole,
  void Function(Map<String, dynamic> member)? onRemove,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 600,
          child: GroupMemberList(
            members: members,
            currentUserId: currentUserId,
            actorRole: actorRole,
            onSetRole: onSetRole,
            onRemove: onRemove,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder memberMenu(String name) => find.descendant(
      of: find.ancestor(
        of: find.text(name),
        matching: find.byType(ListTile),
      ),
      matching: find.byIcon(Icons.more_horiz),
    );

void main() {
  final members = [
    member('owner', groupRoleOwner,
        displayName: 'Ola Owner', createdAt: '2026-01-01T00:00:04Z'),
    member('admin', groupRoleAdmin,
        displayName: 'Ada Admin', createdAt: '2026-01-01T00:00:03Z'),
    member('member', groupRoleMember,
        displayName: 'Mira Member', createdAt: '2026-01-01T00:00:02Z'),
  ];

  testWidgets('orders owner, admin, member and labels each role', (tester) async {
    await pumpList(
      tester,
      members: members,
      currentUserId: 'member',
      actorRole: groupRoleMember,
    );

    expect(find.text('Ola Owner'), findsOneWidget);
    expect(find.text('Ada Admin'), findsOneWidget);
    expect(find.text('Mira Member (you)'), findsOneWidget);
    expect(find.text('Owner'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);
    expect(find.text('Member'), findsOneWidget);

    final ownerY = tester.getTopLeft(find.text('Ola Owner')).dy;
    final adminY = tester.getTopLeft(find.text('Ada Admin')).dy;
    final memberY = tester.getTopLeft(find.text('Mira Member (you)')).dy;
    expect(ownerY, lessThan(adminY));
    expect(adminY, lessThan(memberY));
  });

  testWidgets('a member only sees Leave group on themselves', (tester) async {
    await pumpList(
      tester,
      members: members,
      currentUserId: 'member',
      actorRole: groupRoleMember,
      onRemove: (_) {},
    );

    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();

    expect(find.text('Leave group'), findsOneWidget);
    expect(find.text('Make admin'), findsNothing);
    expect(find.text('Remove from group'), findsNothing);
  });

  testWidgets('an admin can remove members but not other admins', (tester) async {
    final removed = <String>[];
    await pumpList(
      tester,
      members: [
        ...members,
        member('other-admin', groupRoleAdmin,
            displayName: 'Kai Admin', createdAt: '2026-01-01T00:00:01Z'),
      ],
      currentUserId: 'admin',
      actorRole: groupRoleAdmin,
      onRemove: (m) => removed.add(m['user_id'] as String),
    );

    // Self (Leave group) and the plain member (Remove from group) only.
    expect(find.byIcon(Icons.more_horiz), findsNWidgets(2));

    await tester.tap(memberMenu('Mira Member'));
    await tester.pumpAndSettle();
    expect(find.text('Remove from group'), findsOneWidget);
    expect(find.text('Make admin'), findsNothing);

    await tester.tap(find.text('Remove from group'));
    await tester.pumpAndSettle();
    expect(removed, ['member']);
  });

  testWidgets('the owner promotes members and removes admins', (tester) async {
    final roles = <String, String>{};
    final removed = <String>[];
    await pumpList(
      tester,
      members: members,
      currentUserId: 'owner',
      actorRole: groupRoleOwner,
      onSetRole: (m, role) => roles[m['user_id'] as String] = role,
      onRemove: (m) => removed.add(m['user_id'] as String),
    );

    // Everyone can leave, so the owner has a Leave group menu too.
    expect(find.byIcon(Icons.more_horiz), findsNWidgets(3));

    await tester.tap(memberMenu('Ola Owner (you)'));
    await tester.pumpAndSettle();
    expect(find.text('Leave group'), findsOneWidget);
    expect(find.text('Make admin'), findsNothing);
    expect(find.text('Remove admin'), findsNothing);
    expect(find.text('Remove from group'), findsNothing);
    // Dismiss the open menu by tapping the barrier.
    await tester.tapAt(const Offset(20, 580));
    await tester.pumpAndSettle();

    await tester.tap(memberMenu('Mira Member'));
    await tester.pumpAndSettle();
    expect(find.text('Make admin'), findsOneWidget);
    expect(find.text('Remove admin'), findsNothing);
    await tester.tap(find.text('Make admin'));
    await tester.pumpAndSettle();
    expect(roles['member'], groupRoleAdmin);

    await tester.tap(memberMenu('Ada Admin'));
    await tester.pumpAndSettle();
    expect(find.text('Remove admin'), findsOneWidget);
    await tester.tap(find.text('Remove admin'));
    await tester.pumpAndSettle();
    expect(roles['admin'], groupRoleMember);

    await tester.tap(memberMenu('Ada Admin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from group'));
    await tester.pumpAndSettle();
    expect(removed, ['admin']);
  });
}