import 'dart:async';
import 'package:workmanager/workmanager.dart';
import 'ble_service.dart';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task == 'sslAutoConnectTask') {
      try {
        final ble = BLEService();
        if (!ble.currentState.isConnected) {
          await ble.scanAndConnect();
          await Future.delayed(const Duration(seconds: 5));
          await ble.disconnect();
        }
      } catch (e) {
        print('Background task error: \$e');
      }
    }
    return Future.value(true);
  });
}