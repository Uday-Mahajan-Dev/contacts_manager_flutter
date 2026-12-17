import 'package:contacts_manager/app/app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Initializes Flutter bindings and launches the Riverpod-scoped application.
void bootstrap() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const ProviderScope(
      child: ContactsManagerApp(),
    ),
  );
}

void main() => bootstrap();
