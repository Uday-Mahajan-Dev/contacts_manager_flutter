import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Streams a single contact record from the local database by [localId].
///
/// Disables Riverpod's default exponential error retry so local storage errors
/// stay surfaced as a stable error state rather than flickering back to loading.
final contactDetailProvider = StreamProvider.autoDispose
    .family<Contact?, String>((ref, localId) {
      return ref.watch(watchContactByIdUseCaseProvider).call(localId);
    }, retry: (_, _) => null);
