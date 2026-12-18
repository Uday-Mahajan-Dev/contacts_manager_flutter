import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:contacts_manager/core/network/connectivity_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockConnectivity extends Mock implements Connectivity {}

void main() {
  group('ConnectivityPlusService', () {
    late _MockConnectivity mockConnectivity;
    late StreamController<List<ConnectivityResult>> controller;
    late ConnectivityPlusService service;

    setUp(() {
      mockConnectivity = _MockConnectivity();
      controller = StreamController<List<ConnectivityResult>>.broadcast();
      when(
        () => mockConnectivity.onConnectivityChanged,
      ).thenAnswer((_) => controller.stream);
      service = ConnectivityPlusService(mockConnectivity);
    });

    tearDown(() async {
      await controller.close();
    });

    test(
      'hasNetworkTransport returns true when wifi or mobile is present',
      () async {
        when(
          () => mockConnectivity.checkConnectivity(),
        ).thenAnswer((_) async => [ConnectivityResult.wifi]);

        expect(await service.hasNetworkTransport(), isTrue);
      },
    );

    test(
      'hasNetworkTransport returns false when only none is present',
      () async {
        when(
          () => mockConnectivity.checkConnectivity(),
        ).thenAnswer((_) async => [ConnectivityResult.none]);

        expect(await service.hasNetworkTransport(), isFalse);
      },
    );

    test('onConnectivityChanged maps transport list to boolean', () async {
      final events = <bool>[];
      final sub = service.onConnectivityChanged.listen(events.add);

      controller.add([ConnectivityResult.none]);
      controller.add([ConnectivityResult.mobile]);
      await Future<void>.delayed(Duration.zero);

      expect(events, [false, true]);
      await sub.cancel();
    });
  });
}
