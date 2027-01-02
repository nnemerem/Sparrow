import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/presentation/components/sparrow_load_error.dart';

Future<void> pumpError(
  WidgetTester tester, {
  required Widget child,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: child),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('explains the failure and offers a retry', (tester) async {
    var retries = 0;
    await pumpError(
      tester,
      child: SparrowLoadError(
        title: 'Couldn’t load your messages',
        onRetry: () => retries += 1,
      ),
    );

    expect(find.text('Couldn’t load your messages'), findsOneWidget);
    expect(find.text('Something went wrong. Check your connection and try again.'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(retries, 1);
  });

  testWidgets('explains schema drift as an outdated app', (tester) async {
    await pumpError(
      tester,
      child: SparrowLoadError(
        error: 'PostgrestException(code: PGRST204, column does not exist)',
        onRetry: () {},
      ),
    );

    expect(find.textContaining('Update'), findsOneWidget);
  });

  testWidgets('accepts screen-specific copy', (tester) async {
    await pumpError(
      tester,
      child: SparrowLoadError(
        message: 'Notifications are unavailable right now.',
        onRetry: () {},
      ),
    );

    expect(find.text('Notifications are unavailable right now.'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });
}