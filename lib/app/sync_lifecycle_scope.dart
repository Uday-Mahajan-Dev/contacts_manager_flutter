import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/domain/usecases/sync_pending_operations_usecase.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Activates the application's synchronization engine once and triggers
/// background queue flushes on startup and app resume.
class SyncLifecycleScope extends ConsumerStatefulWidget {
  const SyncLifecycleScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<SyncLifecycleScope> createState() => _SyncLifecycleScopeState();
}

class _SyncLifecycleScopeState extends ConsumerState<SyncLifecycleScope>
    with WidgetsBindingObserver {
  late final SyncPendingOperationsUseCase _syncUseCase;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Reading the use case activates syncRepositoryProvider exactly once for the
    // app lifetime without invoking sync inside build().
    _syncUseCase = ref.read(syncPendingOperationsUseCaseProvider);
    unawaited(_triggerSync());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_triggerSync());
    }
  }

  Future<void> _triggerSync() async {
    if (_disposed) {
      return;
    }
    try {
      await _syncUseCase.syncAll();
    } catch (_) {
      // SyncEngine persists operation/contact errors into SQLite; startup and
      // resume triggers must never crash the application shell.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
