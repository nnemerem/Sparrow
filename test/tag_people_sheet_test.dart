import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/post_tags.dart';
import 'package:sparrow/presentation/components/tag_people_sheet.dart';

TaggedPerson person(String id, String username) =>
    TaggedPerson(id: id, username: username, displayName: username.toUpperCase());

Future<void> pumpSheet(
  WidgetTester tester, {
  required Future<List<TaggedPerson>> Function(String query) search,
  List<TaggedPerson> selected = const [],
  ValueChanged<List<TaggedPerson>>? onDone,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 600,
          child: TagPeopleSheet(
            selected: selected,
            search: search,
            onDone: onDone ?? (_) {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('searches, selects and returns the chosen people', (tester) async {
    final queries = <String>[];
    List<TaggedPerson>? done;

    await pumpSheet(
      tester,
      search: (query) async {
        queries.add(query);
        return [person('a', 'alice'), person('b', 'bob')];
      },
      onDone: (people) => done = people,
    );

    expect(find.text('Tag people'), findsOneWidget);
    expect(find.text('@alice'), findsOneWidget);
    expect(find.text('@bob'), findsOneWidget);
    expect(queries.first, '');

    await tester.tap(find.text('ALICE'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 20 tagged'), findsOneWidget);
    expect(find.text('Done (1)'), findsOneWidget);

    await tester.tap(find.text('BOB'));
    await tester.pumpAndSettle();
    expect(find.text('2 of 20 tagged'), findsOneWidget);

    await tester.tap(find.text('Done (2)'));
    await tester.pumpAndSettle();
    expect(done!.map((p) => p.id), ['a', 'b']);
  });

  testWidgets('keeps a previous selection when reopened', (tester) async {
    List<TaggedPerson>? done;
    await pumpSheet(
      tester,
      search: (_) async => [person('a', 'alice')],
      selected: [person('c', 'cara')],
      onDone: (people) => done = people,
    );

    expect(find.text('1 of 20 tagged'), findsOneWidget);
    await tester.tap(find.text('Done (1)'));
    await tester.pumpAndSettle();
    expect(done!.map((p) => p.id), ['c']);
  });

  testWidgets('stops at the tag ceiling', (tester) async {
    final crowd =
        List.generate(25, (index) => person('id-$index', 'user$index'));
    await pumpSheet(tester, search: (_) async => crowd);

    final scrollable = find.byType(Scrollable).first;
    for (var index = 0; index < 25; index++) {
      final tile = find.text('USER$index');
      await tester.scrollUntilVisible(tile, 150, scrollable: scrollable);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }
    expect(find.text('20 of 20 tagged'), findsOneWidget);
  });

  testWidgets('explains an empty result', (tester) async {
    await pumpSheet(tester, search: (_) async => const []);
    expect(find.text('No people found'), findsOneWidget);
  });

  testWidgets('explains a failed search', (tester) async {
    await pumpSheet(tester, search: (_) async => throw Exception('offline'));
    expect(find.text('Could not search for people.'), findsOneWidget);
  });

  testWidgets('debounces typing before searching', (tester) async {
    final queries = <String>[];
    await pumpSheet(
      tester,
      search: (query) async {
        queries.add(query);
        return [person('a', 'alice')];
      },
    );

    await tester.enterText(find.byType(TextField), 'al');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.byType(TextField), 'ali');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(queries.where((q) => q == 'ali'), hasLength(1));
    expect(queries.where((q) => q == 'al'), isEmpty);
  });
}