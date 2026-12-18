import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/presentation/widgets/responsive_content_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child, {double textScaleFactor = 1.0}) {
    return MaterialApp(
      theme: AppTheme.light,
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScaleFactor)),
        child: Scaffold(body: child),
      ),
    );
  }

  group('ResponsiveContentFrame', () {
    testWidgets(
      'uses available width on 320px screen with 2.0x text scale without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          wrap(
            const ResponsiveContentFrame(
              padding: EdgeInsets.all(AppSpacing.lg),
              child: Text('Very long contact details label that wraps safely'),
            ),
            textScaleFactor: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final box = tester.renderObject<RenderBox>(find.byType(Text));
        expect(box.size.width, lessThanOrEqualTo(320));
      },
    );

    testWidgets('fills standard 390px mobile width cleanly', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          const ResponsiveContentFrame(
            child: SizedBox(
              key: Key('probe'),
              width: double.infinity,
              height: 40,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final size = tester.getSize(find.byKey(const Key('probe')));
      expect(size.width, 390);
    });

    testWidgets('centers content and caps width at 680px on 1024px screen', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          const ResponsiveContentFrame(
            child: SizedBox(
              key: Key('probe'),
              width: double.infinity,
              height: 40,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rect = tester.getRect(find.byKey(const Key('probe')));
      expect(rect.width, 680);
      expect(rect.left, closeTo((1024 - 680) / 2, 0.5));
    });
  });
}
