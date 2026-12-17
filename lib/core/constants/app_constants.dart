/// Application-wide configuration constants for networking and timeouts.
abstract final class AppConstants {
  static const String appTitle = 'Contacts Manager';
  static const String apiBaseUrl = 'https://dummyjson.com';

  static const Duration connectTimeout = Duration(seconds: 10);
  static const Duration receiveTimeout = Duration(seconds: 15);
  static const Duration sendTimeout = Duration(seconds: 10);
}

