import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/errors/result.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/domain/usecases/save_contact_usecase.dart';
import 'package:contacts_manager/domain/usecases/sync_pending_operations_usecase.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Immutable UI state for creating or editing a contact locally.
class ContactFormState extends Equatable {
  const ContactFormState({
    this.isSubmitting = false,
    this.submitFailure,
    this.fieldErrors = const {},
  });

  final bool isSubmitting;
  final AppFailure? submitFailure;
  final Map<String, String> fieldErrors;

  ContactFormState copyWith({
    bool? isSubmitting,
    AppFailure? submitFailure,
    bool clearSubmitFailure = false,
    Map<String, String>? fieldErrors,
  }) {
    return ContactFormState(
      isSubmitting: isSubmitting ?? this.isSubmitting,
      submitFailure: clearSubmitFailure
          ? null
          : (submitFailure ?? this.submitFailure),
      fieldErrors: fieldErrors ?? this.fieldErrors,
    );
  }

  @override
  List<Object?> get props => [isSubmitting, submitFailure, fieldErrors];
}

/// Manages local-first create/edit persistence, validation feedback, duplicate
/// submission locking, and optional non-blocking background sync wakeup.
class ContactFormController extends Notifier<ContactFormState> {
  ContactFormController(this.contactLocalId);

  final String? contactLocalId;

  late final SaveContactUseCase _saveContactUseCase;
  bool _isSaving = false;

  @override
  ContactFormState build() {
    _saveContactUseCase = ref.read(saveContactUseCaseProvider);
    return const ContactFormState();
  }

  /// Validates and persists [draft] to SQLite first, returning the saved
  /// [Contact] without waiting for remote synchronization.
  Future<Contact?> submit(ContactDraft draft) async {
    if (_isSaving || state.isSubmitting) {
      return null;
    }

    _isSaving = true;
    state = state.copyWith(
      isSubmitting: true,
      clearSubmitFailure: true,
      fieldErrors: const {},
    );

    try {
      final targetId = contactLocalId;
      final Result<Contact> result = targetId == null
          ? await _saveContactUseCase.create(draft)
          : await _saveContactUseCase.update(targetId, draft);

      if (!ref.mounted) {
        return null;
      }

      switch (result) {
        case Success<Contact>(:final value):
          state = state.copyWith(
            isSubmitting: false,
            clearSubmitFailure: true,
            fieldErrors: const {},
          );
          _scheduleBackgroundSyncIfOnline();
          return value;
        case FailureResult<Contact>(:final failure):
          final errors = failure is ValidationFailure
              ? failure.fieldErrors
              : const <String, String>{};
          state = state.copyWith(
            isSubmitting: false,
            submitFailure: failure,
            fieldErrors: errors,
          );
          return null;
      }
    } catch (_) {
      if (ref.mounted) {
        state = state.copyWith(
          isSubmitting: false,
          submitFailure: const StorageFailure(),
        );
      }
      return null;
    } finally {
      _isSaving = false;
    }
  }

  void clearFieldError(String fieldKey) {
    if (!state.fieldErrors.containsKey(fieldKey)) {
      return;
    }
    final nextErrors = Map<String, String>.from(state.fieldErrors)
      ..remove(fieldKey);
    state = state.copyWith(fieldErrors: nextErrors);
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
      // SyncEngine records retry/error metadata in SQLite; local save stays valid.
    }
  }
}

/// Provides form submission state keyed by optional contact UUID (`null` = create).
final contactFormControllerProvider = NotifierProvider.autoDispose
    .family<ContactFormController, ContactFormState, String?>(
      ContactFormController.new,
    );
