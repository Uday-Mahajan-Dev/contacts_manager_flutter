import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:flutter/material.dart';

/// Minimal Phase 1 shell screen confirming router, theme, and DI bootstrap.
class BootstrapHomeScreen extends StatelessWidget {
  const BootstrapHomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(AppConstants.appTitle),
      ),
      body: const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Offline-first architecture foundation initialized.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}

