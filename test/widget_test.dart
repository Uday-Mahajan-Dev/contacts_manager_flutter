import 'package:contacts_manager/app/app.dart';
import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockConnectivityService extends Mock implements ConnectivityService {}

void main() {
  testWidgets('ContactsManagerApp bootstraps with ProviderScope and go_router', (
    WidgetTester tester,
  ) async {
    final mockConnectivity = _MockConnectivityService();
    when(() => mockConnectivity.onConnectivityChanged)
        .thenAnswer((_) => const Stream<bool>.empty());
    when(() => mockConnectivity.hasNetworkTransport())
        .thenAnswer((_) async => false);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          connectivityServiceProvider.overrideWithValue(mockConnectivity),
        ],
        child: const ContactsManagerApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Contacts Manager'), findsOneWidget);
  });
}
