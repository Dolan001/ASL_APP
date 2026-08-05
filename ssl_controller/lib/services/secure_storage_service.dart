import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SecureStorageService {
  static final SecureStorageService _instance =
      SecureStorageService._internal();
  factory SecureStorageService() => _instance;
  SecureStorageService._internal();

  final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
    iOptions: IOSOptions(
      accountName: 'asl_secure_storage',
    ),
  );

  // Per-device storage pattern: "asl_device_<MAC>" = "{\"name\":\"ASL\",\"secret\":\"...\"}"
  String _normalizeMac(String mac) => mac.replaceAll(':', '').toLowerCase();
  String _deviceKey(String mac) => 'asl_device_${_normalizeMac(mac)}';

  Future<void> saveDeviceSecret(String mac, String secret) async {
    await _storage.write(key: _deviceKey(mac), value: secret);
  }

  Future<String?> getDeviceSecret(String mac) async {
    return await _storage.read(key: _deviceKey(mac));
  }

  Future<bool> hasDeviceSecret(String mac) async {
    String? secret = await getDeviceSecret(mac);
    return secret != null && secret.isNotEmpty;
  }

  Future<void> removeDevice(String mac) async {
    await _storage.delete(key: _deviceKey(mac));
  }

  Future<List<String>> getAllStoredMacs() async {
    final all = await _storage.readAll();
    final macs = <String>[];
    for (var key in all.keys) {
      if (key.startsWith('asl_device_')) {
        // Format for display: 6825dd31fa48 -> 68:25:dd:31:fa:48
        String compact = key.substring('asl_device_'.length);
        String formatted = compact.replaceAllMapped(
          RegExp(r'.{2}'),
          (match) => '${match.group(0)}:',
        );
        macs.add(formatted.substring(0, formatted.length - 1));
      }
    }
    return macs;
  }

  // Legacy token support
  static const String _tokenKey = 'asl_token';
  Future<void> setToken(String token) async {
    await _storage.write(key: _tokenKey, value: token);
  }

  Future<String?> getToken() async {
    return await _storage.read(key: _tokenKey);
  }
}
