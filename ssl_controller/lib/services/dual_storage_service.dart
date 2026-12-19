import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DualStorageService {
  static final DualStorageService _instance = DualStorageService._internal();
  factory DualStorageService() => _instance;
  DualStorageService._internal();

  final _secure = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
    iOptions: IOSOptions(
      accountName: 'asl_secure_storage',
    ),
  );

  String _normalizeMac(String mac) => mac.replaceAll(':', '').toLowerCase();
  String _deviceKey(String mac) => 'asl_device_${_normalizeMac(mac)}';
  String _backupKey(String mac) => 'asl_backup_${_normalizeMac(mac)}';
  String _deviceIdKey(String mac) => 'asl_deviceid_${_normalizeMac(mac)}';
  String _backupIdKey(String mac) => 'asl_backupid_${_normalizeMac(mac)}';
  String _publicKeyKey(String mac) => 'asl_public_${_normalizeMac(mac)}';
  String _pendingKey(String mac) => 'asl_pending_${_normalizeMac(mac)}';
  String _bleIdKey(String mac) => 'asl_ble_id_${_normalizeMac(mac)}';

  Future<void> saveBleRemoteId(String mac, String remoteId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_bleIdKey(mac), remoteId);
  }

  Future<String?> getBleRemoteId(String mac) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getString(_bleIdKey(mac));
  }

  Future<void> savePendingSecret(String mac, String secret) =>
      _secure.write(key: _pendingKey(mac), value: secret);

  Future<String?> getPendingSecret(String mac) =>
      _secure.read(key: _pendingKey(mac));

  Future<void> clearPendingSecret(String mac) =>
      _secure.delete(key: _pendingKey(mac));

  Future<void> clearDeviceSecret(String mac) async {
    await _secure.delete(key: _deviceKey(mac));
    await clearPendingSecret(mac);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_backupKey(mac));
    await prefs.remove('asl_paired_secret');
  }

  Future<void> savePairingIdentity(
      String mac, String deviceId, String publicKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('asl_paired_mac', mac);
    await prefs.setBool('asl_is_paired', true);
    await prefs.setString(_publicKeyKey(mac), publicKey);
    await saveDeviceId(mac, deviceId);
  }

  Future<String?> getPairingPublicKey(String mac) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_publicKeyKey(mac));
  }

  // === Write to BOTH storages ===
  Future<void> saveDeviceSecret(String mac, String secret) async {
    // Secrets are stored only in platform secure storage.
    await _secure.write(key: _deviceKey(mac), value: secret);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('asl_is_paired', true);
    await prefs.setString('asl_paired_mac', mac);
    await prefs.remove(_backupKey(mac));
    await prefs.remove('asl_paired_secret');
  }

  // === Read: secure first, fallback to SharedPreferences ===
  Future<String?> getDeviceSecret(String mac) async {
    // Try secure storage
    String? secret = await _secure.read(key: _deviceKey(mac));
    if (secret != null && secret.isNotEmpty) return secret;

    // One-time migration from legacy plaintext storage, then erase it.
    final prefs = await SharedPreferences.getInstance();
    secret = prefs.getString(_backupKey(mac));
    secret ??= prefs.getString('asl_paired_secret');
    if (secret != null && secret.isNotEmpty) {
      await _secure.write(key: _deviceKey(mac), value: secret);
      await prefs.remove(_backupKey(mac));
      await prefs.remove('asl_paired_secret');
      return secret;
    }

    return null;
  }

  Future<bool> hasDeviceSecret(String mac) async {
    String? secret = await getDeviceSecret(mac);
    return secret != null && secret.isNotEmpty;
  }

  // === Global paired state ===
  Future<bool> isPaired() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('asl_is_paired') ?? false;
  }

  Future<String?> getPairedMac() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('asl_paired_mac');
  }

  // === Device ID storage ===
  Future<void> saveDeviceId(String mac, String deviceId) async {
    await _secure.write(key: _deviceIdKey(mac), value: deviceId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_backupIdKey(mac), deviceId);
  }

  Future<String?> getDeviceId(String mac) async {
    String? id = await _secure.read(key: _deviceIdKey(mac));
    if (id != null && id.isNotEmpty) return id;
    final prefs = await SharedPreferences.getInstance();
    id = prefs.getString(_backupIdKey(mac));
    if (id != null && id.isNotEmpty) return id;
    return null;
  }

  // === Unpair: clear EVERYTHING ===
  Future<void> unpairAll() async {
    final prefs = await SharedPreferences.getInstance();

    // Earlier versions could retain secrets for older scanned devices even
    // though only one MAC is active. Remove every ASL credential on unpair.
    final secureKeys = (await _secure.readAll()).keys;
    for (final key in secureKeys) {
      if (key.startsWith('asl_device_') ||
          key.startsWith('asl_deviceid_') ||
          key.startsWith('asl_pending_') ||
          key == 'asl_token') {
        await _secure.delete(key: key);
      }
    }

    // Clear all SharedPreferences
    await prefs.remove('asl_is_paired');
    await prefs.remove('asl_paired_mac');
    await prefs.remove('asl_paired_secret');

    // Clear any backup keys
    final allKeys = prefs.getKeys();
    for (final key in allKeys) {
      if (key.startsWith('asl_backup_') ||
          key.startsWith('asl_backupid_') ||
          key.startsWith('asl_public_') ||
          key.startsWith('asl_ble_id_')) {
        await prefs.remove(key);
      }
    }
  }

  Future<void> removeDevice(String mac) async {
    await _secure.delete(key: _deviceKey(mac));
    await clearPendingSecret(mac);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_backupKey(mac));
    await prefs.remove(_publicKeyKey(mac));
  }

  Future<List<String>> getAllStoredMacs() async {
    final all = await _secure.readAll();
    final macs = <String>[];
    for (var key in all.keys) {
      if (key.startsWith('asl_device_')) {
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
}
