import 'dart:developer' as developer;
import 'package:workmanager/workmanager.dart';
import 'package:shared_preferences/shared_preferences.dart';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task == 'aslAutoConnectTask') {
      try {
        // Lightweight: set flag that app should reconnect when opened
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('asl_should_reconnect', true);
        developer.log('Set asl_should_reconnect flag', name: 'ASL.BG');
      } catch (e) {
        developer.log('Task error', name: 'ASL.BG', error: e);
      }
    }
    return Future.value(true);
  });
}
