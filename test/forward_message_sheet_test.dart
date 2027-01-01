import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/presentation/components/forward_message_sheet.dart';

Map<String, dynamic> conversation(String id, String name, {bool isGroup = false}) => {
      'id': id,
      'is_group': isGroup,
      if (isGroup) 'group_name': name,
      'participants': [
        {'user_id': 'me'},
        {
          'user_id': 'other-$id',
          'profiles': {'username': name, 'display_name': name},
        },
      ],
    };

Future<void> pumpSheet(
  WidgetTester tester, {
  required Future<List<Map<String, dynamic>>> Function() loadConversations,
  required Future<int> Function(String messageId, List<String> ids) forward,
  ValueChanged<int>? onForwarded,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 600,
          child: ForwardMessageSheet(
            messageId: 'message-1',
            currentConversationId: 'source',
            currentUserId: 'me',
            loadConversations: loadConversations,
            forward: forward,
            onForwarded: onForwarded ?? (_) {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('selects destinations and forwards the message', (tester) async {
    final forwarded = <String, List<String>>{};
    var reported = -1;

    await pumpSheet(
      tester,
      loadConversations: () async => [
        conversation('source', 'Current chat'),
        conversation('direct', 'Cara'),
        conversation('group', 'Studio crew', isGroup: true),
      ],
      forward: (messageId, ids) async {
        forwarded[messageId] = ids;
        return ids.length;
      },
      onForwarded: (count) => reported = count,
    );

    expect(find.text('Forward to…'), findsOneWidget);
    expect(find.text('Current chat'), findsNothing, reason: 'source thread is excluded');
    expect(find.text('Cara'), findsOneWidget);
    expect(find.text('Studio crew'), findsOneWidget);

    // Nothing selected yet: Send is disabled.
    final sendButton = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    expect(sendButton.onPressed, isNull);

    await tester.tap(find.text('Cara'));
    await tester.pumpAndSettle();
    expect(find.text('Send to 1'), findsOneWidget);

    await tester.tap(find.text('Studio crew'));
    await tester.pumpAndSettle();
    expect(find.text('Send to 2'), findsOneWidget);

    await tester.tap(find.text('Send to 2'));
    await tester.pumpAndSettle();

    expect(forwarded['message-1'], ['direct', 'group']);
    expect(reported, 2);
  });

  testWidgets('reports an empty inbox', (tester) async {
    await pumpSheet(
      tester,
      loadConversations: () async => [conversation('source', 'Current chat')],
      forward: (_, __) async => 0,
    );
    expect(find.text('No other conversations to forward to'), findsOneWidget);
  });

  testWidgets('reports a failed forward and keeps the selection', (tester) async {
    await pumpSheet(
      tester,
      loadConversations: () async => [conversation('direct', 'Cara')],
      forward: (_, __) async => throw Exception('offline'),
    );
    await tester.tap(find.text('Cara'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send to 1'));
    await tester.pumpAndSettle();

    expect(find.text('Could not forward the message. Try again.'), findsOneWidget);
    expect(find.text('Send to 1'), findsOneWidget, reason: 'selection is kept for a retry');
  });

  testWidgets('explains a failed conversation load', (tester) async {
    await pumpSheet(
      tester,
      loadConversations: () async => throw Exception('offline'),
      forward: (_, __) async => 0,
    );
    expect(find.text('Could not load your conversations.'), findsOneWidget);
  });
}