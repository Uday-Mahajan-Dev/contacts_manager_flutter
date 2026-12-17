import 'package:equatable/equatable.dart';

/// Base sealed hierarchy for all user-safe application failures.
///
/// Messages in [userMessage] must never contain raw stack traces,
/// credentials, internal URLs, or sensitive payloads.
sealed class AppFailure extends Equatable implements Exception {
  const AppFailure({
    required this.userMessage,
    required this.code,
  });

  final String userMessage;
  final String code;

  @override
  List<Object?> get props => [userMessage, code];
}

/// Connectivity, DNS, TLS, or socket transport failure.
final class NetworkFailure extends AppFailure {
  const NetworkFailure({
    super.userMessage = 'Unable to reach the server. Check your connection.',
    super.code = 'network_error',
  });
}

/// Request, send, or receive timeout failure.
final class TimeoutFailure extends AppFailure {
  const TimeoutFailure({
    super.userMessage = 'The request timed out. Please try again.',
    super.code = 'timeout',
  });
}

/// HTTP response error or malformed payload from the remote server.
final class ServerFailure extends AppFailure {
  const ServerFailure({
    required super.userMessage,
    required super.code,
    this.statusCode,
    required this.isRetryable,
  });

  final int? statusCode;
  final bool isRetryable;

  @override
  List<Object?> get props => [userMessage, code, statusCode, isRetryable];
}

/// Boundary input validation failure.
final class ValidationFailure extends AppFailure {
  const ValidationFailure({
    super.userMessage = 'Please check the highlighted input fields.',
    super.code = 'validation_error',
    this.fieldErrors = const {},
  });

  final Map<String, String> fieldErrors;

  @override
  List<Object?> get props => [userMessage, code, fieldErrors];
}

/// Local SQLite storage failure.
final class StorageFailure extends AppFailure {
  const StorageFailure({
    super.userMessage = 'Unable to save or read local data.',
    super.code = 'storage_error',
  });
}

/// Explicit request cancellation (e.g., superseded search request).
final class CancelledFailure extends AppFailure {
  const CancelledFailure({
    super.userMessage = 'Request was cancelled.',
    super.code = 'cancelled',
  });
}

/// Fallback for unexpected internal exceptions.
final class UnknownFailure extends AppFailure {
  const UnknownFailure({
    super.userMessage = 'An unexpected error occurred. Please try again.',
    super.code = 'unknown_error',
  });
}

