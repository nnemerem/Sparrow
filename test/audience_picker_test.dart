import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/post_audience.dart';
import 'package:sparrow/presentation/components/audience_picker.dart';

Future<void> pumpPicker(
  WidgetTester tester, {
  String? value,
  required void Function(String) onChanged,
  bool enabled = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AudiencePicker(value: value, onChanged: onChanged, enabled: enabled),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the current audience and its explanation', (tester) async {
    await pumpPicker(tester, onChanged: (_) {});

    expect(find.text('Public'), findsOneWidget);
    expect(find.text('Anyone who can see your profile can see this post.'), findsOneWidget);
  });

  testWidgets('explains a narrowed audience', (tester) async {
    await pumpPicker(tester, value: postAudienceCloseFriends, onChanged: (_) {});
    expect(find.text('Close friends'), findsOneWidget);
    expect(find.text('Only your close friends can see this post.'), findsOneWidget);
  });

  testWidgets('reports the chosen audience', (tester) async {
    String? chosen;
    await pumpPicker(tester, onChanged: (value) => chosen = value);

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Followers').last);
    await tester.pumpAndSettle();

    expect(chosen, postAudienceFollowers);
  });

  testWidgets('is inert while disabled', (tester) async {
    String? chosen;
    await pumpPicker(tester, onChanged: (value) => chosen = value, enabled: false);

    final button = tester.widget<DropdownButton<String>>(find.byType(DropdownButton<String>));
    expect(button.onChanged, isNull);
    expect(chosen, isNull);
  });

  testWidgets('an unknown stored value falls back to public', (tester) async {
    await pumpPicker(tester, value: 'nonsense', onChanged: (_) {});
    expect(find.text('Public'), findsOneWidget);
    expect(find.text('Anyone who can see your profile can see this post.'), findsOneWidget);
  });
}