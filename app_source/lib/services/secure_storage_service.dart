import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SecureStorageService {
  static final SecureStorageService _instance = SecureStorageService._internal();
  factory SecureStorageService() => _instance;
  SecureStorageService._internal();

  final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
    iOptions: IOSOptions(
      accountName: 'ssl_secure_storage',
    ),
  );

  static const String _tokenKey = 'ssl_token';
  static const String _deviceNameKey = 'ssl_device_name';

  Future<void> setToken(String token) async {
    await _storage.write(key: _tokenKey, value: token);
  }

  Future<String?> getToken() async {
    return await _storage.read(key: _tokenKey);
  }

  Future<void> setDeviceName(String name) async {
    await _storage.write(key: _deviceNameKey, value: name);
  }

  Future<String?> getDeviceName() async {
    return await _storage.read(key: _deviceNameKey);
  }
}