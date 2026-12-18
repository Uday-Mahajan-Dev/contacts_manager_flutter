import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/presentation/widgets/app_centered_state_view.dart';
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

  group('AppCenteredStateView', () {
    testWidgets('renders icon, title, description, and optional action', (
      WidgetTester tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        wrap(
          AppCenteredStateView(
            icon: Icons.cloud_off_outlined,
            title: "You're offline",
            description: 'Connect to the internet and try again.',
            action: FilledButton(
              onPressed: () => tapped = true,
              child: const Text('Retry'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
      expect(find.text("You're offline"), findsOneWidget);
      expect(
        find.text('Connect to the internet and try again.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('renders without overflow on 320px width and 2.0x text scale', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          const AppCenteredStateView(
            icon: Icons.contacts_outlined,
            title: 'No contacts saved on this device yet',
            description:
                'Tap Retry once connectivity returns or add a contact offline.',
          ),
          textScaleFactor: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });
}
