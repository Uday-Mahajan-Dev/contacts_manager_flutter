import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/app/sync_lifecycle_scope.dart';
import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Root application widget wired to Riverpod, sync lifecycle, and go_router.
class ContactsManagerApp extends ConsumerWidget {
  const ContactsManagerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);

    return SyncLifecycleScope(
      child: MaterialApp.router(
        title: AppConstants.appTitle,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        routerConfig: router,
      ),
    );
  }
}
