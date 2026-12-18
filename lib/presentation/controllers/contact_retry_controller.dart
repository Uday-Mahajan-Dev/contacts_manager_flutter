import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/domain/usecases/sync_pending_operations_usecase.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Immutable UI state for manually retrying synchronization of a failed contact.
class ContactRetryState extends Equatable {
  const ContactRetryState({this.isRetrying = false, this.retryFailure});

  final bool isRetrying;
  final AppFailure? retryFailure;

  ContactRetryState copyWith({
    bool? isRetrying,
    AppFailure? retryFailure,
    bool clearRetryFailure = false,
  }) {
    return ContactRetryState(
      isRetrying: isRetrying ?? this.isRetrying,
      retryFailure: clearRetryFailure
          ? null
          : (retryFailure ?? this.retryFailure),
    );
  }

  @override
  List<Object?> get props => [isRetrying, retryFailure];
}

/// Presentation-layer orchestration for manual single-contact sync retry.
class ContactRetryController extends Notifier<ContactRetryState> {
  ContactRetryController(this.contactLocalId);

  final String contactLocalId;

  late final SyncPendingOperationsUseCase _syncUseCase;
  late final ConnectivityService _connectivityService;
  bool _isRetrying = false;

  @override
  ContactRetryState build() {
    _syncUseCase = ref.read(syncPendingOperationsUseCaseProvider);
    _connectivityService = ref.read(connectivityServiceProvider);
    return const ContactRetryState();
  }

  /// Resets retry backoff for [contactLocalId] and triggers synchronization
  /// when network transport is available.
  Future<bool> retrySync() async {
    if (_isRetrying || state.isRetrying) {
      return false;
    }

    _isRetrying = true;
    state = state.copyWith(isRetrying: true, clearRetryFailure: true);

    try {
      final hasTransport = await _connectivityService.hasNetworkTransport();
      if (!ref.mounted) {
        return false;
      }
      if (!hasTransport) {
        state = state.copyWith(
          isRetrying: false,
          retryFailure: const NetworkFailure(),
        );
        return false;
      }

      await _syncUseCase.retryContact(contactLocalId);
      if (!ref.mounted) {
        return false;
      }

      state = state.copyWith(isRetrying: false, clearRetryFailure: true);
      return true;
    } on AppFailure catch (failure) {
      if (ref.mounted) {
        state = state.copyWith(isRetrying: false, retryFailure: failure);
      }
      return false;
    } catch (_) {
      if (ref.mounted) {
        state = state.copyWith(
          isRetrying: false,
          retryFailure: const UnknownFailure(
            userMessage:
                'Unable to retry sync right now. Your changes remain saved locally.',
          ),
        );
      }
      return false;
    } finally {
      _isRetrying = false;
    }
  }
}

/// Provides manual sync retry state keyed by contact local UUID.
final contactRetryControllerProvider = NotifierProvider.autoDispose
    .family<ContactRetryController, ContactRetryState, String>(
      ContactRetryController.new,
    );
