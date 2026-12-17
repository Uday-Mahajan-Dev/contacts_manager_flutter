import 'package:contacts_manager/app/router.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:contacts_manager/core/network/dio_client.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Provides OS network transport monitoring (overridable in tests).
final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return ConnectivityPlusService();
});

/// Provides the hardened HTTPS-only [Dio] client.
final dioProvider = Provider<Dio>((ref) {
  final dio = createDioClient();
  ref.onDispose(dio.close);
  return dio;
});

/// Provides the application's declarative [GoRouter] instance.
final appRouterProvider = Provider<GoRouter>((ref) {
  final router = createAppRouter();
  ref.onDispose(router.dispose);
  return router;
});

