import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/core/network/dio_client.dart';
import 'package:contacts_manager/core/network/dio_error_mapper.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('createDioClient', () {
    test('configures HTTPS baseUrl and explicit timeouts', () {
      final dio = createDioClient();

      expect(dio.options.baseUrl, AppConstants.apiBaseUrl);
      expect(Uri.parse(dio.options.baseUrl).scheme, 'https');
      expect(dio.options.connectTimeout, AppConstants.connectTimeout);
      expect(dio.options.receiveTimeout, AppConstants.receiveTimeout);
      expect(dio.options.sendTimeout, AppConstants.sendTimeout);
      expect(dio.options.headers.containsKey('Authorization'), isFalse);
    });

    test('rejects non-HTTPS base URLs', () {
      expect(
        () => createDioClient(baseUrl: 'http://dummyjson.com'),
        throwsArgumentError,
      );
      expect(
        () => createDioClient(baseUrl: 'ftp://dummyjson.com'),
        throwsArgumentError,
      );
      expect(() => createDioClient(baseUrl: 'not-a-url'), throwsArgumentError);
    });
  });

  group('DioErrorMapper', () {
    final requestOptions = RequestOptions(path: '/users');

    test(
      'maps timeout exceptions to TimeoutFailure without leaking details',
      () {
        final failure = DioErrorMapper.fromException(
          DioException(
            requestOptions: requestOptions,
            type: DioExceptionType.connectionTimeout,
            message: 'internal socket timeout 10.0.0.1:443',
          ),
        );

        expect(failure, isA<TimeoutFailure>());
        expect(failure.userMessage, isNot(contains('10.0.0.1')));
      },
    );

    test('maps connection errors to NetworkFailure', () {
      final failure = DioErrorMapper.fromException(
        DioException(
          requestOptions: requestOptions,
          type: DioExceptionType.connectionError,
          message: 'SocketException: Failed host lookup',
        ),
      );

      expect(failure, isA<NetworkFailure>());
      expect(failure.userMessage, isNot(contains('SocketException')));
    });

    test('distinguishes transient 5xx/429 vs permanent 4xx ServerFailure', () {
      final transient503 = DioErrorMapper.fromException(
        DioException(
          requestOptions: requestOptions,
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: requestOptions,
            statusCode: 503,
            data: {'secret_debug': 'stacktrace'},
          ),
        ),
      );
      final permanent400 = DioErrorMapper.fromException(
        DioException(
          requestOptions: requestOptions,
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: requestOptions,
            statusCode: 400,
            data: {'message': 'bad input details'},
          ),
        ),
      );

      expect(transient503, isA<ServerFailure>());
      expect((transient503 as ServerFailure).isRetryable, isTrue);
      expect(transient503.userMessage, isNot(contains('stacktrace')));

      expect(permanent400, isA<ServerFailure>());
      expect((permanent400 as ServerFailure).isRetryable, isFalse);
      expect(permanent400.statusCode, 400);
    });

    test('maps cancel exception to CancelledFailure', () {
      final failure = DioErrorMapper.fromException(
        DioException(
          requestOptions: requestOptions,
          type: DioExceptionType.cancel,
        ),
      );

      expect(failure, isA<CancelledFailure>());
    });

    test('maps unknown exceptions to UnknownFailure with safe message', () {
      final failure = DioErrorMapper.fromException(
        StateError('internal secret state dump'),
      );

      expect(failure, isA<UnknownFailure>());
      expect(failure.userMessage, isNot(contains('secret state dump')));
    });
  });
}
