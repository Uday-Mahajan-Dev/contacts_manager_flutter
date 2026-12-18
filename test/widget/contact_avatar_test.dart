import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/presentation/widgets/contact_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Contact _avatarContact(String localId, {String? imageUrl}) {
  final now = DateTime.utc(2026, 12, 17, 12, 0);
  return Contact(
    localId: localId,
    origin: ContactOrigin.local,
    firstName: 'Ada',
    lastName: 'Lovelace',
    email: 'ada@example.com',
    phone: '+1 555-0100',
    imageUrl: imageUrl,
    syncStatus: SyncStatus.localOnly,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(body: Center(child: child)),
    );
  }

  group('ContactAvatar', () {
    testWidgets(
      'produces deterministic palette color for the same localId and distributes across IDs',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          wrap(ContactAvatar(contact: _avatarContact('uuid-alpha'))),
        );
        final container1 = tester.widget<Container>(find.byType(Container));
        final color1 = (container1.decoration! as BoxDecoration).color;

        await tester.pumpWidget(
          wrap(ContactAvatar(contact: _avatarContact('uuid-alpha'))),
        );
        final container2 = tester.widget<Container>(find.byType(Container));
        final color2 = (container2.decoration! as BoxDecoration).color;
        expect(color1, color2);

        final seenIndices = <int>{};
        for (var i = 0; i < 40; i++) {
          seenIndices.add(ContactAvatar.paletteIndexFor('contact-id-$i'));
        }
        expect(seenIndices.length, 5);
      },
    );

    testWidgets('renders initials and preserves sizing without imageUrl', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrap(ContactAvatar(contact: _avatarContact('uuid-1'), size: 64)),
      );

      expect(find.text('AL'), findsOneWidget);
      final size = tester.getSize(find.byType(ContactAvatar));
      expect(size, const Size(64, 64));
    });
  });
}
