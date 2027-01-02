import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/post_tags.dart';
import 'package:sparrow/presentation/components/manage_tags_sheet.dart';

TaggedPerson person(String id, String username) =>
    TaggedPerson(id: id, username: username, displayName: username.toUpperCase());

Future<void> pumpSheet(
  WidgetTester tester, {
  required List<TaggedPerson> initialTags,
  required Future<void> Function(List<String> userIds) onSave,
  Future<List<TaggedPerson>> Function(String query)? search,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 700,
          child: ManageTagsSheet(
            initialTags: initialTags,
            onSave: onSave,
            search: search,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('adds and removes tags, then saves the final set', (tester) async {
    List<String>? saved;

    await pumpSheet(
      tester,
      initialTags: [person('a', 'alice')],
      onSave: (ids) async => saved = ids,
      search: (_) async => [person('b', 'bob'), person('c', 'cara')],
    );

    expect(find.text('Manage tags'), findsOneWidget);
    expect(find.text('Save (1)'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'bo');
    await tester.pumpAndSettle();
    expect(find.text('BOB'), findsOneWidget);

    await tester.tap(find.text('Add').first);
    await tester.pumpAndSettle();
    expect(find.text('Save (2)'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove tag').first);
    await tester.pumpAndSettle();
    expect(find.text('Save (1)'), findsOneWidget);

    await tester.tap(find.text('Save (1)'));
    await tester.pumpAndSettle();
    expect(saved, ['b']);
  });

  testWidgets('explains an empty tag list', (tester) async {
    await pumpSheet(tester, initialTags: const [], onSave: (_) async {});
    expect(find.text('Nobody is tagged yet'), findsOneWidget);
    expect(find.text('Save (0)'), findsOneWidget);
  });

  testWidgets('keeps the sheet open when saving fails', (tester) async {
    await pumpSheet(
      tester,
      initialTags: [person('a', 'alice')],
      onSave: (_) async => throw Exception('offline'),
    );

    await tester.tap(find.text('Save (1)'));
    await tester.pumpAndSettle();

    expect(find.text('Could not save the tags. Try again.'), findsOneWidget);
    expect(find.text('Save (1)'), findsOneWidget, reason: 'the edit is kept for a retry');
  });

  testWidgets('refuses to exceed the tag ceiling', (tester) async {
    final full = List.generate(20, (index) => person('id-$index', 'user$index'));
    await pumpSheet(
      tester,
      initialTags: full,
      onSave: (_) async {},
      search: (_) async => [person('extra', 'extra')],
    );

    await tester.enterText(find.byType(TextField), 'ex');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add').first);
    await tester.pumpAndSettle();

    expect(find.text('A post can tag at most 20 people.'), findsOneWidget);
    expect(find.text('Save (20)'), findsOneWidget);
  });

  testWidgets('explains a failed search', (tester) async {
    await pumpSheet(
      tester,
      initialTags: const [],
      onSave: (_) async {},
      search: (_) async => throw Exception('offline'),
    );

    await tester.enterText(find.byType(TextField), 'al');
    await tester.pumpAndSettle();
    expect(find.text('Could not search for people.'), findsOneWidget);
  });
}