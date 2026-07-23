import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import '../models/ble_device.dart';
import '../models/device_state.dart';
import 'crypto_service.dart';
import 'dual_storage_service.dart';
import 'ble_logger.dart';

class BLEService {
  static final BLEService _instance = BLEService._internal();
  factory BLEService() => _instance;
  BLEService._internal();

  BluetoothDevice? _device;
  BluetoothCharacteristic? _commandChar;
  BluetoothCharacteristic? _notifyChar;
  StreamSubscription? _notifySub;
  StreamSubscription? _connSub;
  StreamSubscription? _scanSub;

  final _stateController = StreamController<DeviceState>.broadcast();
  Stream<DeviceState> get stateStream => _stateController.stream;

  final _devicesController = StreamController<List<BleDevice>>.broadcast();
  Stream<List<BleDevice>> get devicesStream => _devicesController.stream;

  DeviceState _state = DeviceState();
  DeviceState get currentState => _state;

  final List<BleDevice> _scannedDevices = [];
  List<BleDevice> get scannedDevices => List.unmodifiable(_scannedDevices);

  final _storage = DualStorageService();
  final _logger = BleLogger();

  String _currentMac = '';
  String? _deviceSecret;

  // Memory cache for current session
  String _lastKnownMac = '';
  String? _lastKnownSecret;
  String? _deviceId;
  bool _shouldRegisterAfterAuth = false;
  bool _isAuthenticating = false;

  // Auto-reconnect timer
  Timer? _autoScanTimer;
  bool _isAutoScanning = false;

  static const String targetDeviceName = 'ASL';

  void _updateStatus(String s) {
    _state.statusMessage = s;
    _stateController.add(_state);
  }

  void _log(String msg) {
    _logger.log(msg);
  }

  // === Initialize memory cache from persistent storage ===
  Future<void> initializeFromStorage() async {
    String? mac = await _storage.getPairedMac();
    if (mac != null && mac.isNotEmpty) {
      String? secret = await _storage.getDeviceSecret(mac);
      String? deviceId = await _storage.getDeviceId(mac);
      if (secret != null && secret.isNotEmpty) {
        _lastKnownMac = mac;
        _lastKnownSecret = secret;
        _deviceSecret = secret;
        _log('> Memory cache initialized from storage: $mac');
      }
      if (deviceId != null && deviceId.isNotEmpty) {
        _deviceId = deviceId;
        _log('> Device ID restored: $deviceId');
      }
    }
  }

  Future<void> startScan() async {
    _scannedDevices.clear();
    _devicesController.add([]);
    _updateStatus('Scanning...');
    _log('> Scan started...');

    await FlutterBluePlus.startScan(
      timeout: const Duration(seconds: 5),
    );

    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      for (var r in results) {
        final name = r.device.platformName.isNotEmpty
            ? r.device.platformName
            : r.advertisementData.localName;
        if (name.isEmpty) continue;

        final device = BleDevice(
          name: name,
          deviceId: r.device.remoteId.str,
          rssi: r.rssi,
        );

        final existing = _scannedDevices.indexWhere((d) => d.deviceId == device.deviceId);
        if (existing >= 0) {
          _scannedDevices[existing] = device;
        } else {
          _scannedDevices.add(device);
        }
      }
      _devicesController.add(List.from(_scannedDevices));
    });
  }

  Future<void> stopScan() async {
    await FlutterBluePlus.stopScan();
    _scanSub?.cancel();
  }

  Future<void> connect(BleDevice bleDevice) async {
    _updateStatus('Connecting...');
    _log('> Connecting to ${bleDevice.name}...');
    _stopAutoScan(); // Stop auto-scan when manually connecting

    try {
      final device = BluetoothDevice.fromId(bleDevice.deviceId);

      await device.connect(autoConnect: false, mtu: null);
      _device = device;

      await device.requestMtu(517);
      _log('> MTU requested: 517');

      _connSub?.cancel();
      _connSub = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          _updateStatus('Disconnected — reconnecting...');
          _log('< Disconnected');
          _cleanup();
        }
      });

      List<BluetoothService> services = await device.discoverServices();
      for (var svc in services) {
        for (var char in svc.characteristics) {
          if (char.properties.write) {
            _commandChar = char;
          }
          if (char.properties.notify) {
            _notifyChar = char;
          }
        }
      }

      if (_notifyChar != null) {
        await _notifyChar!.setNotifyValue(true);
        _notifySub?.cancel();
        _notifySub = _notifyChar!.lastValueStream.listen((value) async {
          await _handleNotification(value);
        });
      }

      _state.isConnected = true;
      _state.isAuthenticated = false;
      _updateStatus('Connected - Verifying device...');
      _log('< Connected');

      // If reconnecting to known device, send CHECK immediately
      // Only load from storage if memory cache is empty
      if (_deviceId == null || _deviceId!.isEmpty) {
        _deviceId = await _storage.getDeviceId(_lastKnownMac);
      }
      if (_deviceSecret == null || _deviceSecret!.isEmpty) {
        _deviceSecret = await _storage.getDeviceSecret(_lastKnownMac);
      }
      if (_deviceId != null && _deviceId!.isNotEmpty && _deviceSecret != null && _deviceSecret!.isNotEmpty) {
        _log('> CHECK:$_deviceId');
        await _sendPlain('CHECK:$_deviceId:$_deviceSecret');
      } else {
        // Unknown device, request MAC first
        _updateStatus('Connected - Requesting MAC...');
        await _sendPlain('MAC?');
      }

      // Retry MAC request after 1s if no response yet
      Future.delayed(const Duration(milliseconds: 1000), () async {
        if (_currentMac.isEmpty && _state.isConnected && _deviceId == null) {
          _log('> Retrying MAC request...');
          await _sendPlain('MAC?');
        }
      });
    } catch (e) {
      _updateStatus('Connection failed: $e');
      _log('ERROR: Connection failed: $e');
      _startAutoScan(); // Restart auto-scan on connection failure
    }
  }

  // === AUTO-RECONNECT ===
  void _startAutoScan() {
    if (_isAutoScanning) return;
    if (_lastKnownMac.isEmpty) return;

    _isAutoScanning = true;
    _autoScanTimer?.cancel();

    // Set up scan results listener so _scannedDevices gets populated
    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      for (var r in results) {
        final name = r.device.platformName.isNotEmpty
            ? r.device.platformName
            : r.advertisementData.localName;
        if (name.isEmpty) continue;
        final device = BleDevice(
          name: name,
          deviceId: r.device.remoteId.str,
          rssi: r.rssi,
        );
        final existing = _scannedDevices.indexWhere((d) => d.deviceId == device.deviceId);
        if (existing >= 0) {
          _scannedDevices[existing] = device;
        } else {
          _scannedDevices.add(device);
        }
      }
      _devicesController.add(List.from(_scannedDevices));
    });

    _autoScanTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (_state.isConnected || !_isAutoScanning) return;

      _updateStatus('Scanning for ASL... (auto-reconnect)');
      _log('> Auto-scanning for ASL...');

      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 3));

      await Future.delayed(const Duration(seconds: 3));

      // Check if ASL appeared
      final asl = _scannedDevices.firstWhere(
        (d) => d.name == targetDeviceName,
        orElse: () => BleDevice(name: '', deviceId: '', rssi: 0),
      );

      if (asl.name.isNotEmpty) {
        _log('> ASL found via auto-scan! Auto-connecting...');
        await stopScan();
        await connect(asl);
      }

      await FlutterBluePlus.stopScan();
    });
  }

  void _stopAutoScan() {
    _isAutoScanning = false;
    _autoScanTimer?.cancel();
    _autoScanTimer = null;
  }

  Future<void> authenticate() async {
    if (_isAuthenticating) {
      _log('> Authenticate ignored: already in progress');
      return;
    }
    _isAuthenticating = true;

    // Try cache or storage before failing
    if (_deviceSecret == null || _deviceSecret!.isEmpty) {
      if (_lastKnownMac.isNotEmpty && _lastKnownSecret != null) {
        _deviceSecret = _lastKnownSecret;
        _currentMac = _lastKnownMac;
        _log('> Restored device secret from memory cache (MAC: $_currentMac)');
      } else if (_currentMac.isNotEmpty) {
        _deviceSecret = await _storage.getDeviceSecret(_currentMac);
        if (_deviceSecret != null) {
          _log('> Loaded device secret from dual storage (MAC: $_currentMac)');
        }
      }
    }

    if (_deviceSecret == null || _deviceSecret!.isEmpty) {
      _isAuthenticating = false;
      _updateStatus('No secret for this device. Scan QR code.');
      _log('ERROR: No device secret stored (MAC: $_currentMac, cache: $_lastKnownMac)');
      return;
    }

    _updateStatus('Authenticating...');
    _log('> CHALLENGE sent');
    await _sendPlain('CHALLENGE');
  }

  Future<void> _handleNotification(List<int> value) async {
    if (value.isEmpty) return;

    String msg = utf8.decode(value, allowMalformed: true).trim();
    _log('< $msg');

    if (msg.startsWith('MAC:')) {
      _currentMac = msg.substring(4).trim();
      _log('< MAC: $_currentMac');

      // Try dual storage first
      String? storedSecret = await _storage.getDeviceSecret(_currentMac);
      String? storedId = await _storage.getDeviceId(_currentMac);
      if (storedSecret != null && storedSecret.isNotEmpty && storedId != null && storedId.isNotEmpty) {
        _deviceSecret = storedSecret;
        _deviceId = storedId;
        _lastKnownMac = _currentMac;
        _lastKnownSecret = storedSecret;
        _updateStatus('Device recognized. Tap Token to authenticate.');
        _log('> Device recognized from storage: $_currentMac');
        // Send CHECK with both deviceId and deviceSecret
        _log('> CHECK:$_deviceId');
        await _sendPlain('CHECK:$_deviceId:$_deviceSecret');
      } else {
        _updateStatus('Unknown device. Scan QR code to pair.');
        _log('> Unknown device: $_currentMac');
      }
    } else if (msg == 'CHECK_OK') {
      _updateStatus('Device verified. Tap Token to authenticate.');
      _log('< CHECK_OK');
      // Request MAC if we don't have it yet
      if (_currentMac.isEmpty) {
        await _sendPlain('MAC?');
      }
    } else if (msg == 'REJECTED') {
      _isAuthenticating = false;
      _state.isConnected = true;
      _state.isAuthenticated = false;
      _updateStatus('Device paired to another phone. Touch wire tips together for 5 seconds, then scan QR again.');
      _log('< REJECTED - this device is bound to another phone');
      // Stop all reconnection attempts — user must wire-reset or use paired phone
      _stopAutoScan();
      // Keep _lastKnownMac, _deviceId, _lastKnownSecret for manual retry
    } else if (msg == 'REGISTER_OK') {
      _shouldRegisterAfterAuth = false;
      _updateStatus('Device registered. Tap Token to authenticate.');
      _log('< REGISTER_OK');
    } else if (msg == 'AUTH_OK') {
      _isAuthenticating = false;
      _state.isAuthenticated = true;
      _updateStatus('Authenticated');
      _log('< Authenticated');
      // Auto-register device on first successful auth
      if (_shouldRegisterAfterAuth && _deviceId != null && _deviceId!.isNotEmpty) {
        _log('> REGISTER:$_deviceId');
        await _sendPlain('REGISTER:$_deviceId');
      }
    } else if (msg.startsWith('CHALLENGE:')) {
      String nonce = msg.substring(10).trim();
      _log('< CHALLENGE:$nonce');
      if (_deviceSecret != null && _deviceSecret!.isNotEmpty) {
        String response = CryptoService.computeResponse(nonce, _deviceSecret!);
        _log('> RESPONSE:****');
        await _sendPlain('RESPONSE:$response');
      } else {
        _log('ERROR: No device secret available for challenge response');
        _updateStatus('Authentication error. Re-scan QR code.');
      }
    } else if (msg == 'AUTH_FAIL') {
      _isAuthenticating = false;
      _state.isAuthenticated = false;
      _updateStatus('Authentication failed');
      _log('< AUTH_FAIL');
    } else if (msg.startsWith('STATE:')) {
      _state.isArmed = msg.contains('ARMED');
      _state.lastResponse = msg;
      _stateController.add(_state);
    } else if (msg == 'PANIC TRIGGERED') {
      _state.alarmTriggered = true;
      _state.lastResponse = msg;
      _stateController.add(_state);
    } else {
      _state.lastResponse = msg;
      _stateController.add(_state);
    }
  }

  Future<void> saveDeviceFromQR(String qrData) async {
    // Parse ASL://MAC/DEVICE_SECRET/DEVICE_ID
    if (!qrData.startsWith('ASL://')) return;
    String rest = qrData.substring(6);
    List<String> parts = rest.split('/');
    if (parts.length >= 3) {
      String mac = parts[0];
      String deviceSecret = parts[1];
      String deviceId = parts[2];
      await _storage.saveDeviceSecret(mac, deviceSecret);
      await _storage.saveDeviceId(mac, deviceId);
      _deviceSecret = deviceSecret;
      _deviceId = deviceId;
      _currentMac = mac;
      _lastKnownMac = mac;
      _lastKnownSecret = deviceSecret;
      _log('> Device saved from QR: $mac, id=$deviceId');
    }
  }

  String _generateDeviceId() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final rand = Random.secure();
    return List.generate(16, (_) => chars[rand.nextInt(chars.length)]).join();
  }

  Future<bool> isPaired() async {
    return await _storage.isPaired();
  }

  Future<String?> getPairedMac() async {
    return await _storage.getPairedMac();
  }

  Future<void> unpairAll() async {
    // Disconnect first so ESP32 restarts advertising
    if (_state.isConnected) {
      await disconnect();
    }
    await _storage.unpairAll();
    _lastKnownMac = '';
    _lastKnownSecret = null;
    _currentMac = '';
    _deviceSecret = null;
    _deviceId = null;
    _shouldRegisterAfterAuth = false;
    _isAuthenticating = false;
    _scannedDevices.clear();
    _devicesController.add([]);
    _stopAutoScan();
    _state.isConnected = false;
    _stateController.add(_state);
    _log('> All pairing data cleared');
  }

  Future<void> sendCommand(String cmd) async {
    if (_commandChar == null) {
      _updateStatus('Not connected');
      return;
    }
    if (!_state.isAuthenticated) {
      _updateStatus('Not authenticated');
      return;
    }
    _log('> $cmd');
    await _sendPlain(cmd);
  }

  // Send plaintext
  Future<void> _sendPlain(String msg) async {
    if (_commandChar == null) return;
    Uint8List bytes = Uint8List.fromList(utf8.encode(msg));
    await _commandChar!.write(bytes, withoutResponse: false);
  }

  void _cleanup() {
    // Clear auth flags to prevent "already in progress" leaks
    _isAuthenticating = false;
    _shouldRegisterAfterAuth = false;
    // Robustly preserve cache: if we know the current MAC, keep it
    if (_currentMac.isNotEmpty) {
      _lastKnownMac = _currentMac;
      if (_deviceSecret != null && _deviceSecret!.isNotEmpty) {
        _lastKnownSecret = _deviceSecret;
      }
    }
    // Preserve deviceId for reconnect CHECK
    // (storage read may return null, but we already have it in memory)
    _state = DeviceState();
    _currentMac = '';
    _deviceSecret = null;
    _stateController.add(_state);

    // Start safe auto-scan with 1-second delay if we have a known device
    if (_lastKnownMac.isNotEmpty) {
      _log('> Reconnect scan starting in 1s...');
      Future.delayed(const Duration(seconds: 1), () {
        if (!_state.isConnected && _lastKnownMac.isNotEmpty) {
          _startAutoScan();
        }
      });
    }
  }

  Future<void> disconnect() async {
    _stopAutoScan();
    if (_device != null) {
      await _device!.disconnect();
    }
    _cleanup();
  }

  void dispose() {
    _stopAutoScan();
    _notifySub?.cancel();
    _connSub?.cancel();
    _scanSub?.cancel();
    _stateController.close();
    _devicesController.close();
  }
}
