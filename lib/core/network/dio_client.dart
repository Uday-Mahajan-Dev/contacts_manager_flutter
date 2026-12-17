import 'dart:developer' as developer;

import 'package:contacts_manager/core/constants/app_constants.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// Builds a hardened [Dio] instance restricted to HTTPS endpoints.
Dio createDioClient({
  String baseUrl = AppConstants.apiBaseUrl,
  HttpClientAdapter? adapter,
}) {
  final parsed = Uri.tryParse(baseUrl);
  if (parsed == null ||
      !parsed.hasScheme ||
      parsed.scheme.toLowerCase() != 'https' ||
      parsed.host.isEmpty) {
    throw ArgumentError.value(
      baseUrl,
      'baseUrl',
      'Only valid HTTPS base URLs are permitted.',
    );
  }

  final dio = Dio(
    BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: AppConstants.connectTimeout,
      receiveTimeout: AppConstants.receiveTimeout,
      sendTimeout: AppConstants.sendTimeout,
      headers: const <String, String>{
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      },
    ),
  );

  if (adapter != null) {
    dio.httpClientAdapter = adapter;
  }

  if (kDebugMode) {
    dio.interceptors.add(_SanitizedDebugLogInterceptor());
  }

  return dio;
}

/// Logs only non-sensitive HTTP metadata in debug builds.
///
/// Never logs query values, headers, or request/response bodies to avoid
/// leaking PII or credentials into device logs.
class _SanitizedDebugLogInterceptor extends Interceptor {
  static const String _startTimeKey = '_sanitized_start_ms';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra[_startTimeKey] = DateTime.now().millisecondsSinceEpoch;
    developer.log(
      'HTTP ${options.method} ${options.path}',
      name: 'network',
    );
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    final elapsedMs = _elapsedMs(response.requestOptions);
    developer.log(
      'HTTP ${response.requestOptions.method} ${response.requestOptions.path} '
      '-> ${response.statusCode ?? '-'} (${elapsedMs}ms)',
      name: 'network',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final elapsedMs = _elapsedMs(err.requestOptions);
    developer.log(
      'HTTP ${err.requestOptions.method} ${err.requestOptions.path} '
      '-> error:${err.type.name} status:${err.response?.statusCode ?? '-'} '
      '(${elapsedMs}ms)',
      name: 'network',
    );
    handler.next(err);
  }

  int _elapsedMs(RequestOptions options) {
    final start = options.extra[_startTimeKey];
    if (start is int) {
      return DateTime.now().millisecondsSinceEpoch - start;
    }
    return -1;
  }
}

