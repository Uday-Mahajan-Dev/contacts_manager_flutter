/// Application-wide configuration constants for networking, pagination, and UX.
abstract final class AppConstants {
  static const String appTitle = 'Contacts Manager';
  static const String apiBaseUrl = 'https://dummyjson.com';

  static const int defaultPageSize = 20;
  static const Duration searchDebounceDuration = Duration(milliseconds: 350);

  static const Duration connectTimeout = Duration(seconds: 10);
  static const Duration receiveTimeout = Duration(seconds: 15);
  static const Duration sendTimeout = Duration(seconds: 10);
}
