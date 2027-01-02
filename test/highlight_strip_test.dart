import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/presentation/components/highlight_strip.dart';

Map<String, dynamic> highlight(String id, String title, {String? ownerId}) => {
      'id': id,
      'title': title,
      if (ownerId != null) 'user_id': ownerId,
    };

Future<void> pumpStrip(
  WidgetTester tester, {
  required List<Map<String, dynamic>> highlights,
  required void Function(Map<String, dynamic>) onOpen,
  void Function(Map<String, dynamic>)? onEdit,
  VoidCallback? onCreate,
  String? currentUserId,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            SizedBox(
              height: 120,
              child: HighlightStrip(
                highlights: highlights,
                onOpen: onOpen,
                onEdit: onEdit,
                onCreate: onCreate,
                currentUserId: currentUserId,
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('renders titles and reports taps', (tester) async {
    Map<String, dynamic>? opened;
    await pumpStrip(
      tester,
      highlights: [highlight('h1', 'Studio days'), highlight('h2', 'Travel')],
      onOpen: (value) => opened = value,
    );

    expect(find.text('Studio days'), findsOneWidget);
    expect(find.text('Travel'), findsOneWidget);
    expect(find.byIcon(Icons.add), findsNothing);

    await tester.tap(find.text('Travel'));
    await tester.pumpAndSettle();
    expect(opened?['id'], 'h2');
  });

  testWidgets('offers a create tile only when asked', (tester) async {
    var created = 0;
    await pumpStrip(
      tester,
      highlights: const [],
      onOpen: (_) {},
      onCreate: () => created++,
    );

    expect(find.text('New'), findsOneWidget);
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    expect(created, 1);
  });

  testWidgets('long press edits only manageable highlights', (tester) async {
    Map<String, dynamic>? edited;
    await pumpStrip(
      tester,
      highlights: [
        highlight('mine', 'Mine', ownerId: 'me'),
        highlight('theirs', 'Theirs', ownerId: 'someone'),
      ],
      onOpen: (_) {},
      onEdit: (value) => edited = value,
      currentUserId: 'me',
    );

    await tester.longPress(find.text('Theirs'));
    await tester.pumpAndSettle();
    expect(edited, isNull);

    await tester.longPress(find.text('Mine'));
    await tester.pumpAndSettle();
    expect(edited?['id'], 'mine');
  });

  testWidgets('renders nothing without highlights or a create tile', (tester) async {
    await pumpStrip(tester, highlights: const [], onOpen: (_) {});
    expect(find.byType(HighlightStrip), findsOneWidget);
    expect(find.byType(ListView), findsNothing);
  });
}