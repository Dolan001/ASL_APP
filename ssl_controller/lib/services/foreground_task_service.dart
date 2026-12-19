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
  bool _backgroundAuthenticated = false;
  DateTime? _backgroundReadyAt;

  Future<void> _publishAuthentication(bool authenticated) async {
    if (_backgroundAuthenticated == authenticated) return;
    _backgroundAuthenticated = authenticated;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('asl_background_authenticated', authenticated);
  }

  Future<void> _publishReleased(bool released) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('asl_background_released', released);
  }

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    _stateSubscription = _ble.stateStream.listen((state) {
      if (!_active) return;
      unawaited(_publishAuthentication(state.isAuthenticated));
      final label = state.isAuthenticated
          ? 'Authenticated in background'
          : state.statusMessage;
      unawaited(FlutterForegroundTask.updateService(notificationText: label));
    });
    _pollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_checkRequested()),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('asl_background_authenticated', false);
    await _publishReleased(true);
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
        _backgroundReadyAt = null;
        await _ble.stopBackgroundWorker();
        await _publishAuthentication(false);
        await _publishReleased(true);
        await FlutterForegroundTask.stopService();
        return;
      }
      var requested = prefs.getBool('asl_should_reconnect') ?? false;
      if (!requested && !await FlutterForegroundTask.isAppOnForeground) {
        // Android can background the activity without delivering a UI handoff
        // callback. The opted-in service must still resume reconnecting.
        await prefs.setBool('asl_should_reconnect', true);
        requested = true;
      }
      if (requested && !_active) {
        if (_backgroundReadyAt == null) {
          _backgroundReadyAt = DateTime.now().add(const Duration(seconds: 4));
          await FlutterForegroundTask.updateService(
            notificationText: 'Preparing to reconnect',
          );
        }
        if (DateTime.now().isBefore(_backgroundReadyAt!)) return;
        _backgroundReadyAt = null;
        _active = true;
        await _publishReleased(false);
        await FlutterForegroundTask.updateService(
          notificationText: 'Searching for ASL',
        );
        await _ble.initializeFromStorage(backgroundWorker: true);
      } else if (!requested && _active) {
        _active = false;
        _backgroundReadyAt = null;
        await _ble.stopBackgroundWorker();
        await _publishAuthentication(false);
        await _publishReleased(true);
        await FlutterForegroundTask.updateService(
          notificationText: 'Ready to reconnect when ASL is closed',
        );
      }
      if (!requested) _backgroundReadyAt = null;
    } catch (error, stack) {
      developer.log('Background reconnect failed',
          name: 'ASL.FG', error: error, stackTrace: stack);
      _active = false;
      _backgroundReadyAt = null;
      await _ble.stopBackgroundWorker();
      await _publishAuthentication(false);
      await _publishReleased(true);
    } finally {
      _checking = false;
    }
  }

  @override
  void onReceiveData(Object data) {
    if (data == 'background' || data == 'foreground') {
      unawaited(_checkRequested());
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    _pollTimer?.cancel();
    _active = false;
    await _ble.stopBackgroundWorker();
    await _publishAuthentication(false);
    await _publishReleased(true);
    await _stateSubscription?.cancel();
  }
}
