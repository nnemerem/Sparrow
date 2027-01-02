import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/presentation/components/highlight_editor_sheet.dart';

Map<String, dynamic> story(String id, String caption) => {
      'id': id,
      'caption': caption,
    };

Future<void> pumpSheet(
  WidgetTester tester, {
  Map<String, dynamic>? highlight,
  List<String> initialStoryIds = const [],
  required List<Map<String, dynamic>> stories,
  required Future<void> Function(String title, List<String> storyIds) onSave,
  Future<void> Function()? onDelete,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 700,
          child: HighlightEditorSheet(
            highlight: highlight,
            initialStoryIds: initialStoryIds,
            stories: stories,
            onSave: onSave,
            onDelete: onDelete,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('creates a highlight from a title and picked stories', (tester) async {
    String? savedTitle;
    List<String>? savedIds;

    await pumpSheet(
      tester,
      stories: [story('s1', 'First'), story('s2', 'Second')],
      onSave: (title, ids) async {
        savedTitle = title;
        savedIds = ids;
      },
    );

    expect(find.text('New highlight'), findsOneWidget);
    expect(find.text('0 stories selected'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '  Studio days  ');
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();
    expect(find.text('2 stories selected'), findsOneWidget);

    await tester.tap(find.text('Create highlight'));
    await tester.pumpAndSettle();

    expect(savedTitle, 'Studio days', 'the title is trimmed before saving');
    expect(savedIds, ['s1', 's2'], 'picked stories are sent in pick order');
  });

  testWidgets('refuses an empty title', (tester) async {
    var saved = false;
    await pumpSheet(
      tester,
      stories: [story('s1', 'First')],
      onSave: (_, __) async => saved = true,
    );

    await tester.tap(find.text('Create highlight'));
    await tester.pumpAndSettle();

    expect(saved, isFalse);
    expect(find.text('A highlight title needs 1 to 40 characters.'), findsOneWidget);
  });

  testWidgets('keeps the sheet open when saving fails', (tester) async {
    await pumpSheet(
      tester,
      stories: [story('s1', 'First')],
      onSave: (_, __) async => throw Exception('offline'),
    );

    await tester.enterText(find.byType(TextField), 'Travel');
    await tester.tap(find.text('Create highlight'));
    await tester.pumpAndSettle();

    expect(find.text('Could not save the highlight. Try again.'), findsOneWidget);
    expect(find.text('Create highlight'), findsOneWidget, reason: 'the edit is kept');
  });

  testWidgets('edits an existing highlight and can delete it', (tester) async {
    var deleted = false;
    await pumpSheet(
      tester,
      highlight: {'id': 'h1', 'title': 'Old name', 'user_id': 'me'},
      initialStoryIds: const ['s1'],
      stories: [story('s1', 'First'), story('s2', 'Second')],
      onSave: (_, __) async {},
      onDelete: () async => deleted = true,
    );

    expect(find.text('Edit highlight'), findsOneWidget);
    expect(find.text('1 story selected'), findsOneWidget);
    expect(find.text('Save changes'), findsOneWidget);

    await tester.tap(find.text('Delete highlight'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });

  testWidgets('explains an empty story list', (tester) async {
    await pumpSheet(tester, stories: const [], onSave: (_, __) async {});
    expect(find.text('You have no stories to highlight yet'), findsOneWidget);
  });
}