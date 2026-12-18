import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/presentation/widgets/sync_status_badge.dart';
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

  group('SyncStatusBadge', () {
    testWidgets(
      'renders distinct labels, icons, and accessibility semantics for all states',
      (WidgetTester tester) async {
        const expected = <SyncStatus, (String, IconData)>{
          SyncStatus.pending: ('Pending', Icons.schedule_outlined),
          SyncStatus.inFlight: ('Syncing', Icons.sync),
          SyncStatus.synced: ('Synced', Icons.cloud_done_outlined),
          SyncStatus.localOnly: ('Local only', Icons.smartphone_outlined),
          SyncStatus.failed: ('Failed', Icons.error_outline),
        };

        for (final entry in expected.entries) {
          await tester.pumpWidget(wrap(SyncStatusBadge(status: entry.key)));
          await tester.pumpAndSettle();

          expect(find.text(entry.value.$1), findsOneWidget);
          expect(find.byIcon(entry.value.$2), findsOneWidget);
          expect(
            find.bySemanticsLabel('Sync status: ${entry.value.$1}'),
            findsOneWidget,
          );
        }
      },
    );

    testWidgets(
      'renders cleanly on 320px width and 2.0x text scale without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          wrap(
            const SyncStatusBadge(status: SyncStatus.localOnly),
            textScaleFactor: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Local only'), findsOneWidget);
      },
    );

    testWidgets(
      'animates status transitions via AnimatedSwitcher and respects disableAnimations',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          wrap(const SyncStatusBadge(status: SyncStatus.pending)),
        );
        expect(find.byType(AnimatedSwitcher), findsOneWidget);
        expect(find.text('Pending'), findsOneWidget);

        await tester.pumpWidget(
          wrap(const SyncStatusBadge(status: SyncStatus.synced)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Synced'), findsOneWidget);
        expect(find.bySemanticsLabel('Sync status: Synced'), findsOneWidget);

        // With reduced motion enabled, transition completes immediately with zero duration.
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: const MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: Center(
                  child: SyncStatusBadge(status: SyncStatus.pending),
                ),
              ),
            ),
          ),
        );
        final switcher = tester.widget<AnimatedSwitcher>(
          find.byType(AnimatedSwitcher),
        );
        expect(switcher.duration, Duration.zero);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: const MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: Center(child: SyncStatusBadge(status: SyncStatus.failed)),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Failed'), findsOneWidget);
        expect(find.text('Pending'), findsNothing);
      },
    );
  });
}
