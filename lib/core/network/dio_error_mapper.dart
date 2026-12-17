import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:dio/dio.dart';

/// Maps networking and parsing exceptions into user-safe [AppFailure] values.
abstract final class DioErrorMapper {
  static AppFailure fromException(Object error) {
    if (error is AppFailure) {
      return error;
    }

    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
          return const TimeoutFailure();
        case DioExceptionType.cancel:
          return const CancelledFailure();
        case DioExceptionType.connectionError:
        case DioExceptionType.badCertificate:
          return const NetworkFailure();
        case DioExceptionType.badResponse:
          return _mapHttpStatus(error.response?.statusCode);
        case DioExceptionType.unknown:
          return const NetworkFailure();
      }
    }

    if (error is FormatException || error is TypeError) {
      return const ServerFailure(
        userMessage: 'Received an unexpected response from the server.',
        code: 'malformed_response',
        isRetryable: false,
      );
    }

    return const UnknownFailure();
  }

  static ServerFailure _mapHttpStatus(int? statusCode) {
    if (statusCode == null) {
      return const ServerFailure(
        userMessage: 'Server returned an invalid response.',
        code: 'server_unknown_status',
        isRetryable: true,
      );
    }

    if (statusCode == 429 || statusCode >= 500) {
      return ServerFailure(
        userMessage: 'Service is temporarily unavailable. Will retry shortly.',
        code: 'server_transient_$statusCode',
        statusCode: statusCode,
        isRetryable: true,
      );
    }

    if (statusCode == 404) {
      return const ServerFailure(
        userMessage: 'The requested record was not found on the server.',
        code: 'server_not_found',
        statusCode: 404,
        isRetryable: false,
      );
    }

    return ServerFailure(
      userMessage: 'The server rejected the request (HTTP $statusCode).',
      code: 'server_client_error_$statusCode',
      statusCode: statusCode,
      isRetryable: false,
    );
  }
}

