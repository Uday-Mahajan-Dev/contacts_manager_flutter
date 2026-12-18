import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/usecases/delete_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/sync_pending_operations_usecase.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Immutable UI state for deleting a contact from SQLite.
class ContactDeleteState extends Equatable {
  const ContactDeleteState({this.isDeleting = false, this.deleteFailure});

  final bool isDeleting;
  final AppFailure? deleteFailure;

  ContactDeleteState copyWith({
    bool? isDeleting,
    AppFailure? deleteFailure,
    bool clearDeleteFailure = false,
  }) {
    return ContactDeleteState(
      isDeleting: isDeleting ?? this.isDeleting,
      deleteFailure: clearDeleteFailure
          ? null
          : (deleteFailure ?? this.deleteFailure),
    );
  }

  @override
  List<Object?> get props => [isDeleting, deleteFailure];
}

/// Presentation-layer orchestration for optimistic local contact deletion
/// and optional non-blocking background synchronization wakeup.
class ContactDeleteController extends Notifier<ContactDeleteState> {
  ContactDeleteController(this.contactLocalId);

  final String contactLocalId;

  late final DeleteContactUseCase _deleteContactUseCase;
  bool _isDeleting = false;

  @override
  ContactDeleteState build() {
    _deleteContactUseCase = ref.read(deleteContactUseCaseProvider);
    return const ContactDeleteState();
  }

  /// Deletes [contactLocalId] transactionally in SQLite first.
  ///
  /// Returns `true` only when local deletion succeeded.
  Future<bool> deleteContact() async {
    if (_isDeleting || state.isDeleting) {
      return false;
    }

    _isDeleting = true;
    state = state.copyWith(isDeleting: true, clearDeleteFailure: true);

    try {
      final result = await _deleteContactUseCase(contactLocalId);
      if (!ref.mounted) {
        return false;
      }

      switch (result) {
        case Success<void>():
          state = state.copyWith(isDeleting: false, clearDeleteFailure: true);
          _scheduleBackgroundSyncIfOnline();
          return true;
        case FailureResult<void>(:final failure):
          state = state.copyWith(isDeleting: false, deleteFailure: failure);
          return false;
      }
    } catch (_) {
      if (ref.mounted) {
        state = state.copyWith(
          isDeleting: false,
          deleteFailure: const StorageFailure(),
        );
      }
      return false;
    } finally {
      _isDeleting = false;
    }
  }

  void _scheduleBackgroundSyncIfOnline() {
    final connectivityService = ref.read(connectivityServiceProvider);
    final syncUseCase = ref.read(syncPendingOperationsUseCaseProvider);
    unawaited(_runBackgroundSyncIfOnline(connectivityService, syncUseCase));
  }

  static Future<void> _runBackgroundSyncIfOnline(
    ConnectivityService connectivityService,
    SyncPendingOperationsUseCase syncUseCase,
  ) async {
    try {
      final hasTransport = await connectivityService.hasNetworkTransport();
      if (!hasTransport) {
        return;
      }
      await syncUseCase.syncAll();
    } catch (_) {
      // SyncEngine persists queue retry/error state; local deletion remains valid.
    }
  }
}

/// Provides deletion state keyed by contact local UUID.
final contactDeleteControllerProvider = NotifierProvider.autoDispose
    .family<ContactDeleteController, ContactDeleteState, String>(
      ContactDeleteController.new,
    );
