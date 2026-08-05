import 'dart:async';
import 'dart:developer' as developer;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

// === Foreground Task Handler ===
// This runs in the background service and continuously scans for ASL

@pragma('vm:entry-point')
void startForegroundTaskCallback() {
  FlutterForegroundTask.setTaskHandler(ASLForegroundTaskHandler());
}

class ASLForegroundTaskHandler extends TaskHandler {
  Timer? _scanTimer;
  bool _isScanning = false;
  DateTime? _lastLaunchRequest;

  static const String targetDeviceName = 'ASL';
  static const String serviceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    developer.log('Foreground service started', name: 'ASL.FG');
    _startContinuousScanning();
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Not used - we use Timer instead for more control
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    developer.log('Foreground service destroyed', name: 'ASL.FG');
    _scanTimer?.cancel();
    _scanTimer = null;
    await FlutterBluePlus.stopScan();
  }

  void _startContinuousScanning() {
    _scanTimer?.cancel();

    // Scan every 4 seconds (slightly faster than UI timer)
    _scanTimer = Timer.periodic(const Duration(seconds: 4), (_) async {
      if (_isScanning) return;
      if (_lastLaunchRequest != null &&
          DateTime.now().difference(_lastLaunchRequest!) <
              const Duration(seconds: 30)) {
        return;
      }

      // Check if we should be scanning
      final prefs = await SharedPreferences.getInstance();
      final shouldReconnect = prefs.getBool('asl_should_reconnect') ?? false;
      final isPaired = prefs.getString('asl_paired_mac')?.isNotEmpty ?? false;

      if (!shouldReconnect || !isPaired) {
        developer.log('No reconnect needed or not paired', name: 'ASL.FG');
        return;
      }

      try {
        _isScanning = true;
        developer.log('Scanning for ASL', name: 'ASL.FG');

        await FlutterBluePlus.startScan(timeout: const Duration(seconds: 3));
        await Future.delayed(const Duration(seconds: 3));
        await FlutterBluePlus.stopScan();

        // Check scan results
        final results = await FlutterBluePlus.scanResults.first;
        for (var r in results) {
          final name = r.device.platformName.isNotEmpty
              ? r.device.platformName
              : r.advertisementData.advName;
          final advertisesAslService = r.advertisementData.serviceUuids.any(
            (uuid) => uuid.str.toLowerCase() == serviceUuid,
          );
          if (name == targetDeviceName && advertisesAslService) {
            final now = DateTime.now();
            final canLaunch = _lastLaunchRequest == null ||
                now.difference(_lastLaunchRequest!) >
                    const Duration(seconds: 30);
            if (canLaunch) {
              _lastLaunchRequest = now;
              developer.log(
                'Paired ASL service found; automatic app launch disabled',
                name: 'ASL.FG',
              );
            }
            break;
          }
        }
      } catch (e) {
        developer.log('Scan error', name: 'ASL.FG', error: e);
      } finally {
        _isScanning = false;
      }
    });
  }
}
