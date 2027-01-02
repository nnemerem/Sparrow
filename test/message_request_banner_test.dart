import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/presentation/components/message_request_banner.dart';

void main() {
  testWidgets('shows Accept and Delete and reports taps', (tester) async {
    var accepted = 0;
    var deleted = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageRequestBanner(
            onAccept: () => accepted++,
            onDelete: () => deleted++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Message request'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);

    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    expect(accepted, 1);
    expect(deleted, 0);

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, 1);
    expect(accepted, 1);
  });

  testWidgets('disables both actions while busy', (tester) async {
    var accepted = 0;
    var deleted = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageRequestBanner(
            onAccept: () => accepted++,
            onDelete: () => deleted++,
            isBusy: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final acceptButton = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    final deleteButton = tester.widget<TextButton>(find.byType(TextButton));
    expect(acceptButton.onPressed, isNull);
    expect(deleteButton.onPressed, isNull);

    await tester.tap(find.text('Accept'), warnIfMissed: false);
    await tester.tap(find.text('Delete'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(accepted, 0);
    expect(deleted, 0);
  });
}