import 'dart:async';
import 'dart:developer' as developer;
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ble_service.dart';

// The Android foreground service owns its own Flutter engine. It never opens
// the app UI; it runs the same authenticated BLE flow after the UI hands off.
@pragma('vm:entry-point')
void startForegroundTaskCallback() {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  FlutterForegroundTask.setTaskHandler(ASLForegroundTaskHandler());
}

class ASLForegroundTaskHandler extends TaskHandler {
  final BLEService _ble = BLEService();
  Timer? _pollTimer;
  StreamSubscription? _stateSubscription;
  bool _active = false;
  bool _checking = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    _stateSubscription = _ble.stateStream.listen((state) {
      if (!_active) return;
      final label = state.isAuthenticated
          ? 'Authenticated in background'
          : state.statusMessage;
      unawaited(FlutterForegroundTask.updateService(notificationText: label));
    });
    _pollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_checkRequested()),
    );
    await _checkRequested();
  }

  Future<void> _checkRequested() async {
    if (_checking) return;
    _checking = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload(); // Main and service isolates have separate caches.
      final enabled = prefs.getBool(BLEService.backgroundReconnectPreferenceKey) ??
          false;
      final allowNextStart =
          prefs.getBool(BLEService.allowNextStartPreferenceKey) ?? false;
      if (!enabled || !allowNextStart) {
        _active = false;
        await _ble.stopBackgroundWorker();
        await FlutterForegroundTask.stopService();
        return;
      }
      final requested = prefs.getBool('asl_should_reconnect') ?? false;
      if (requested && !_active) {
        _active = true;
        await FlutterForegroundTask.updateService(
          notificationText: 'Searching for ASL',
        );
        await _ble.initializeFromStorage(backgroundWorker: true);
      } else if (!requested && _active) {
        _active = false;
        await _ble.stopBackgroundWorker();
        await FlutterForegroundTask.updateService(
          notificationText: 'Ready to reconnect when ASL is closed',
        );
      }
    } catch (error, stack) {
      developer.log('Background reconnect failed',
          name: 'ASL.FG', error: error, stackTrace: stack);
      _active = false;
      await _ble.stopBackgroundWorker();
    } finally {
      _checking = false;
    }
  }

  @override
  void onReceiveData(Object data) {
    if (data == 'background') unawaited(_checkRequested());
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    _pollTimer?.cancel();
    _active = false;
    await _ble.stopBackgroundWorker();
    await _stateSubscription?.cancel();
  }
}
