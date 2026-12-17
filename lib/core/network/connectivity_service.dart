import 'package:connectivity_plus/connectivity_plus.dart';

/// Abstraction over OS network interface monitoring.
///
/// Note: Having an active network transport (e.g. Wi-Fi or cellular) does NOT
/// guarantee internet reachability. Callers must still handle HTTP failures.
abstract interface class ConnectivityService {
  Stream<bool> get onConnectivityChanged;

  Future<bool> hasNetworkTransport();
}

/// [ConnectivityService] implementation backed by `connectivity_plus`.
class ConnectivityPlusService implements ConnectivityService {
  ConnectivityPlusService([Connectivity? connectivity])
      : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  @override
  Stream<bool> get onConnectivityChanged => _connectivity.onConnectivityChanged
      .map(_hasActiveTransport)
      .distinct();

  @override
  Future<bool> hasNetworkTransport() async {
    final results = await _connectivity.checkConnectivity();
    return _hasActiveTransport(results);
  }

  static bool _hasActiveTransport(List<ConnectivityResult> results) {
    return results.any((result) => result != ConnectivityResult.none);
  }
}

