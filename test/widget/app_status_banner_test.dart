import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/presentation/widgets/app_status_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child, {double textScaleFactor = 1.0}) {
    return MaterialApp(
      theme: AppTheme.light,
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScaleFactor)),
        child: Scaffold(body: Center(child: child)),
      ),
    );
  }

  group('AppStatusBanner', () {
    testWidgets('renders all supported tones with distinct icons and text', (
      WidgetTester tester,
    ) async {
      const cases = <(AppBannerTone, IconData, String)>[
        (AppBannerTone.info, Icons.info_outline, 'Informational message'),
        (AppBannerTone.success, Icons.check_circle_outline, 'Success message'),
        (AppBannerTone.warning, Icons.warning_amber_rounded, 'Warning message'),
        (AppBannerTone.failure, Icons.error_outline, 'Failure message'),
      ];

      for (final item in cases) {
        await tester.pumpWidget(
          wrap(AppStatusBanner(tone: item.$1, message: item.$3)),
        );
        await tester.pumpAndSettle();

        expect(find.text(item.$3), findsOneWidget);
        expect(find.byIcon(item.$2), findsOneWidget);
      }
    });

    testWidgets(
      'triggers optional action callback and fits 320px at 2.0x scale',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var retried = false;
        await tester.pumpWidget(
          wrap(
            AppStatusBanner(
              tone: AppBannerTone.failure,
              message: 'Unable to reach server right now.',
              actionLabel: 'Retry',
              onAction: () => retried = true,
            ),
            textScaleFactor: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(retried, isTrue);
      },
    );
  });
}
