import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

Future<void> pumpIcon(
  WidgetTester tester, {
  required Widget child,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: Center(child: child)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('asset paths', () {
    test('accepts a bare name or a full asset path', () {
      expect(SparrowIcon.asset('heart'), 'assets/icons/heart.svg');
      expect(SparrowIcon.asset('heart.svg'), 'assets/icons/heart.svg');
      expect(
        SparrowIcon.asset(SparrowIcon.asset('heart_filled')),
        'assets/icons/heart_filled.svg',
      );
    });

    test('recovers the name from an asset path', () {
      expect(SparrowIcon.nameFromAsset('assets/icons/tag.svg'), 'tag.svg');
      expect(SparrowIcon.nameFromAsset('tag'), 'tag');
    });
  });

  testWidgets('tints the icon with the requested colour', (tester) async {
    await pumpIcon(
      tester,
      child: SparrowIcon('heart', size: 32, color: SparrowColors.primary),
    );

    final picture = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(picture.width, 32);
    expect(picture.colorFilter, isNotNull);
  });

  testWidgets('falls back to the ambient icon colour', (tester) async {
    await pumpIcon(
      tester,
      child: IconTheme(
        data: const IconThemeData(color: SparrowColors.textSecondary),
        child: SparrowIcon('search'),
      ),
    );

    final picture = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(picture.colorFilter, isNotNull);
  });

  testWidgets('leaves artwork untinted when tint is disabled', (tester) async {
    await pumpIcon(tester, child: SparrowIcon('brand_logo', tint: false));

    final picture = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(picture.colorFilter, isNull);
  });

  testWidgets('exposes a semantics label instead of the asset path',
      (tester) async {
    final handle = tester.ensureSemantics();
    await pumpIcon(
      tester,
      child: SparrowIcon('heart', semanticsLabel: 'Like'),
    );

    expect(find.bySemanticsLabel('Like'), findsOneWidget);
    handle.dispose();
  });
}
