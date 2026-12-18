import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppLockService {
  static const preferenceKey = 'asl_app_lock_enabled';
  static final ValueNotifier<bool?> enabledChanges = ValueNotifier<bool?>(null);
  static int _activePrompts = 0;
  static bool get promptActive => _activePrompts > 0;
  final LocalAuthentication _auth = LocalAuthentication();

  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(preferenceKey) ?? false;
  }

  Future<void> setEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(preferenceKey, enabled);
    enabledChanges.value = enabled;
  }

  Future<bool> isAvailable() => _auth.isDeviceSupported();

  Future<bool> authenticate() async {
    _activePrompts++;
    try {
      return await _auth.authenticate(
        localizedReason: 'Unlock ASL Controller',
        biometricOnly: false,
        persistAcrossBackgrounding: true,
      );
    } finally {
      _activePrompts--;
    }
  }
}
