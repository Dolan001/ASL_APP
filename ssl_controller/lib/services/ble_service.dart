import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/ble_device.dart';
import '../models/device_state.dart';
import 'crypto_service.dart';
import 'dual_storage_service.dart';
import 'ble_logger.dart';
import 'foreground_task_service.dart';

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
  Timer? _verificationTimeout;
  Timer? _authenticationTimeout;

  final _stateController = StreamController<DeviceState>.broadcast();
  Stream<DeviceState> get stateStream => _stateController.stream;

  final _devicesController = StreamController<List<BleDevice>>.broadcast();
  Stream<List<BleDevice>> get devicesStream => _devicesController.stream;

  DeviceState _state = DeviceState();
  DeviceState get currentState => _state;

  final List<BleDevice> _scannedDevices = [];
  final Set<String> _aslServiceDeviceIds = {};
  List<BleDevice> get scannedDevices => List.unmodifiable(_scannedDevices);

  final _storage = DualStorageService();
  final _logger = BleLogger();

  String _currentMac = '';
  String? _deviceSecret;

  // Memory cache for current session
  String _lastKnownMac = '';
  String? _lastKnownSecret;
  String? _deviceId;
  bool _isAuthenticating = false;
  String? _expectedServerProof;
  Uint8List? _sessionKey;
  int _nextClientSequence = 1;
  int _expectedServerSequence = 1;
  bool _isSendingSecureCommand = false;
  bool _protocolMismatch = false;

  // Auto-reconnect timer
  Timer? _autoScanTimer;
  bool _isAutoScanning = false;
  bool _autoScanCycleRunning = false;

  static const String targetDeviceName = 'ASL';
  static const String serviceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String rxUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String txUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

  String _normalizeMac(String mac) => mac.replaceAll(':', '').toLowerCase();

  bool _constantTimeEquals(String received, String expected) {
    if (received.length != expected.length) return false;
    var difference = 0;
    for (var i = 0; i < received.length; i++) {
      difference |= received.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return difference == 0;
  }

  void _updateStatus(String s) {
    _state.statusMessage = s;
    _stateController.add(_state);
  }

  void _log(String msg) {
    _logger.log(msg);
  }

  Future<void> _setReconnectRequested(bool requested) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('asl_should_reconnect', requested);
  }

  void _startAuthenticationTimeout() {
    _authenticationTimeout?.cancel();
    _authenticationTimeout = Timer(const Duration(seconds: 12), () {
      if (_isAuthenticating) {
        _isAuthenticating = false;
        _expectedServerProof = null;
        _clearSecureSession();
        _state.isAuthenticated = false;
        _updateStatus('Authentication timed out. Tap Authenticate to retry.');
      }
    });
  }

  void _clearSecureSession() {
    _sessionKey?.fillRange(0, _sessionKey!.length, 0);
    _sessionKey = null;
    _nextClientSequence = 1;
    _expectedServerSequence = 1;
    _isSendingSecureCommand = false;
  }

  // === Initialize memory cache from persistent storage ===
  Future<void> initializeFromStorage() async {
    // Older builds started a scanner that could force the UI back into the
    // foreground. Stop it during migration; reconnect only while the app is
    // intentionally open.
    await stopForegroundService();
    await _setReconnectRequested(false);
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
      _startAutoScan();
    }
  }

  Future<void> startScan() async {
    _scannedDevices.clear();
    _aslServiceDeviceIds.clear();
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
            : r.advertisementData.advName;
        final advertisesAslService = r.advertisementData.serviceUuids.any(
          (uuid) => uuid.str.toLowerCase() == serviceUuid,
        );
        if (name != targetDeviceName || !advertisesAslService) continue;
        _aslServiceDeviceIds.add(r.device.remoteId.str);

        final device = BleDevice(
          name: name,
          deviceId: r.device.remoteId.str,
          rssi: r.rssi,
        );

        final existing =
            _scannedDevices.indexWhere((d) => d.deviceId == device.deviceId);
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
    _protocolMismatch = false;
    _clearSecureSession();
    _updateStatus('Connecting...');
    _log('> Connecting to ${bleDevice.name}...');
    _stopAutoScan(); // Stop auto-scan when manually connecting

    BluetoothDevice? connectingDevice;
    try {
      final device = BluetoothDevice.fromId(bleDevice.deviceId);
      connectingDevice = device;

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

      _commandChar = null;
      _notifyChar = null;
      final services = await device.discoverServices();
      for (final svc in services) {
        if (svc.uuid.str.toLowerCase() != serviceUuid) continue;
        for (final char in svc.characteristics) {
          final uuid = char.uuid.str.toLowerCase();
          if (uuid == rxUuid && char.properties.write) {
            _commandChar = char;
          } else if (uuid == txUuid && char.properties.notify) {
            _notifyChar = char;
          }
        }
      }

      if (_commandChar == null || _notifyChar == null) {
        throw StateError(
            'ASL protocol-v3 service or characteristics not found');
      }

      await _notifyChar!.setNotifyValue(true);
      _notifySub?.cancel();
      _notifySub = _notifyChar!.lastValueStream.listen((value) async {
        await _handleNotification(value);
      });

      _state.isConnected = true;
      _state.isAuthenticated = false;
      await _setReconnectRequested(false);
      _updateStatus('Connected - Verifying device...');
      _log('< Connected');

      // Restore credentials if this is a known pairing. The secret is never sent.
      if (_deviceId == null || _deviceId!.isEmpty) {
        _deviceId = await _storage.getDeviceId(_lastKnownMac);
      }
      if (_deviceSecret == null || _deviceSecret!.isEmpty) {
        _deviceSecret = await _storage.getDeviceSecret(_lastKnownMac);
      }
      // Notifications are active before the first protocol command.
      await Future.delayed(const Duration(milliseconds: 350));
      await _sendPlain('HELLO');
      _verificationTimeout?.cancel();
      _verificationTimeout = Timer(const Duration(seconds: 5), () {
        if (_state.isConnected && _currentMac.isEmpty) {
          _log('ERROR: Device identification timed out');
          unawaited(disconnect());
        }
      });
    } catch (e) {
      try {
        await connectingDevice?.disconnect();
      } catch (_) {
        // Preserve the original connection error.
      }
      _device = null;
      _commandChar = null;
      _notifyChar = null;
      _state.isConnected = false;
      _updateStatus('Connection failed: $e');
      _log('ERROR: Connection failed: $e');
      _startAutoScan(); // Restart auto-scan on connection failure
    }
  }

  // === FOREGROUND SERVICE ===
  Future<void> startForegroundService() async {
    if (await FlutterForegroundTask.isRunningService) {
      _log('> Foreground service already running');
      return;
    }

    _log('> Starting foreground service for background BLE scanning');

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'asl_foreground',
        channelName: 'ASL Background Scan',
        channelDescription: 'Scanning for ASL device when app is closed',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: true,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );

    // Set the flag so foreground service knows to scan
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('asl_should_reconnect', true);

    await FlutterForegroundTask.startService(
      notificationTitle: 'ASL Controller',
      notificationText: 'Scanning for ASL device...',
      callback: startForegroundTaskCallback,
    );

    _log('> Foreground service started');
  }

  Future<void> stopForegroundService() async {
    if (await FlutterForegroundTask.isRunningService) {
      _log('> Stopping foreground service');
      await FlutterForegroundTask.stopService();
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
            : r.advertisementData.advName;
        final advertisesAslService = r.advertisementData.serviceUuids.any(
          (uuid) => uuid.str.toLowerCase() == serviceUuid,
        );
        if (name != targetDeviceName || !advertisesAslService) continue;
        _aslServiceDeviceIds.add(r.device.remoteId.str);
        final device = BleDevice(
          name: name,
          deviceId: r.device.remoteId.str,
          rssi: r.rssi,
        );
        final existing =
            _scannedDevices.indexWhere((d) => d.deviceId == device.deviceId);
        if (existing >= 0) {
          _scannedDevices[existing] = device;
        } else {
          _scannedDevices.add(device);
        }
      }
      _devicesController.add(List.from(_scannedDevices));
    });

    // Do not wait for the first periodic tick. Start immediately, then retry
    // every four seconds only while disconnected.
    unawaited(_runAutoScanCycle());
    _autoScanTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_runAutoScanCycle());
    });
  }

  Future<void> _runAutoScanCycle() async {
    if (_state.isConnected || !_isAutoScanning || _autoScanCycleRunning) {
      return;
    }
    _autoScanCycleRunning = true;

    try {
      _scannedDevices.clear();
      _aslServiceDeviceIds.clear();
      _updateStatus('Scanning for ASL... (auto-reconnect)');
      _log('> Auto-scanning for ASL...');

      await FlutterBluePlus.stopScan();
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 2));

      // Connect as soon as the scan listener reports a matching service rather
      // than waiting for the entire scan timeout.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (!_state.isConnected && DateTime.now().isBefore(deadline)) {
        final asl = _scannedDevices.firstWhere(
          (d) =>
              d.name == targetDeviceName &&
              _aslServiceDeviceIds.contains(d.deviceId),
          orElse: () => BleDevice(name: '', deviceId: '', rssi: 0),
        );
        if (asl.name.isNotEmpty) {
          _log('> ASL found via auto-scan! Auto-connecting...');
          await FlutterBluePlus.stopScan();
          await connect(asl);
          return;
        }
        await Future.delayed(const Duration(milliseconds: 100));
      }
    } finally {
      await FlutterBluePlus.stopScan();
      _autoScanCycleRunning = false;
    }
  }

  void _stopAutoScan() {
    _isAutoScanning = false;
    _autoScanTimer?.cancel();
    _autoScanTimer = null;
    _autoScanCycleRunning = false;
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
      _log(
          'ERROR: No device secret stored (MAC: $_currentMac, cache: $_lastKnownMac)');
      return;
    }

    _updateStatus('Authenticating...');
    _expectedServerProof = null;
    _log('> HELLO sent for protocol-v3 authentication');
    _startAuthenticationTimeout();
    await _sendPlain('HELLO');
  }

  Future<void> _handleNotification(List<int> value) async {
    if (value.isEmpty) return;

    String msg = utf8.decode(value, allowMalformed: true).trim();
    var securePayload = false;
    if (msg.startsWith('SEC:')) {
      final key = _sessionKey;
      final deviceId = _deviceId;
      if (!_state.isAuthenticated ||
          key == null ||
          deviceId == null ||
          _currentMac.isEmpty) {
        _log('ERROR: Secure response received without an active session');
        await disconnect();
        return;
      }
      try {
        msg = await CryptoService.decryptResponse(
          envelope: msg,
          sessionKey: key,
          deviceId: deviceId,
          mac: _currentMac,
          expectedSequence: _expectedServerSequence,
        );
        _expectedServerSequence++;
        securePayload = true;
        _log('< [secure] $msg');
      } catch (error) {
        _log('ERROR: Secure response rejected: $error');
        _updateStatus('Secure channel verification failed');
        await disconnect();
        return;
      }
    } else if (msg.startsWith('AUTH_OK:')) {
      _log('< AUTH_OK:[proof hidden]');
    } else {
      _log('< $msg');
    }

    if (msg.startsWith('HELLO|')) {
      _verificationTimeout?.cancel();
      final parts = msg.split('|');
      if (parts.length != 4 || parts[1] != '3') {
        _protocolMismatch = true;
        _isAuthenticating = false;
        _updateStatus(
          'Firmware update required: protocol v3 is not available.',
        );
        _log('ERROR: Invalid HELLO response');
        await disconnect();
        return;
      }

      final reportedMac = parts[2].trim();
      final serverNonce = parts[3].trim().toLowerCase();
      final validMac =
          RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$').hasMatch(reportedMac);
      final validNonce = RegExp(r'^[0-9a-f]{32}$').hasMatch(serverNonce);
      if (!validMac || !validNonce) {
        _isAuthenticating = false;
        _updateStatus('Malformed device identity response');
        await disconnect();
        return;
      }

      _currentMac = reportedMac;
      String? storedSecret = await _storage.getDeviceSecret(_currentMac);
      String? storedId = await _storage.getDeviceId(_currentMac);
      final expectedMac = _lastKnownMac.isEmpty ||
          _normalizeMac(_lastKnownMac) == _normalizeMac(_currentMac);
      if (expectedMac &&
          storedSecret != null &&
          storedSecret.isNotEmpty &&
          storedId != null &&
          storedId.isNotEmpty) {
        _deviceSecret = storedSecret;
        _deviceId = storedId;
        _lastKnownMac = _currentMac;
        _lastKnownSecret = storedSecret;
        if (!_isAuthenticating) {
          _isAuthenticating = true;
          _updateStatus('Device verified. Authenticating...');
          _startAuthenticationTimeout();
          _log('> Protocol-v3 device recognized: $_currentMac');
        }

        final clientNonce = CryptoService.generateClientNonce();
        final clientProof = CryptoService.computeClientProof(
          secret: _deviceSecret!,
          deviceId: _deviceId!,
          mac: _currentMac,
          serverNonce: serverNonce,
          clientNonce: clientNonce,
        );
        _expectedServerProof = CryptoService.computeServerProof(
          secret: _deviceSecret!,
          deviceId: _deviceId!,
          mac: _currentMac,
          serverNonce: serverNonce,
          clientNonce: clientNonce,
        );
        _sessionKey = CryptoService.deriveSessionKey(
          secret: _deviceSecret!,
          deviceId: _deviceId!,
          mac: _currentMac,
          serverNonce: serverNonce,
          clientNonce: clientNonce,
        );
        _nextClientSequence = 1;
        _expectedServerSequence = 1;
        _log('> AUTH protocol-v3 proof sent');
        await _sendPlain('AUTH:$_deviceId:$clientNonce:$clientProof');
      } else {
        _isAuthenticating = false;
        _updateStatus('Unknown device. Scan QR code to pair.');
        _log('> Unknown device: $_currentMac');
        await disconnect();
      }
    } else if (msg.startsWith('AUTH_OK:')) {
      final receivedServerProof =
          msg.substring('AUTH_OK:'.length).trim().toLowerCase();
      final expectedServerProof = _expectedServerProof;
      if (!_isAuthenticating ||
          expectedServerProof == null ||
          !_constantTimeEquals(receivedServerProof, expectedServerProof)) {
        _state.isAuthenticated = false;
        _isAuthenticating = false;
        _expectedServerProof = null;
        _clearSecureSession();
        _updateStatus('Device verification failed');
        _log('ERROR: Invalid protocol-v3 server proof');
        await disconnect();
        return;
      }
      _isAuthenticating = false;
      _authenticationTimeout?.cancel();
      _expectedServerProof = null;
      if (_sessionKey == null) {
        _state.isAuthenticated = false;
        _updateStatus('Secure session setup failed');
        await disconnect();
        return;
      }
      _state.isAuthenticated = true;
      _updateStatus('Authenticated');
      _log('< Authenticated');
    } else if (msg == 'AUTH_FAIL' || msg == 'AUTH_LOCKED') {
      _isAuthenticating = false;
      _authenticationTimeout?.cancel();
      _expectedServerProof = null;
      _clearSecureSession();
      _state.isAuthenticated = false;
      _updateStatus(msg == 'AUTH_LOCKED'
          ? 'Authentication locked; reconnect required'
          : 'Authentication failed');
      _log('< $msg');
    } else if (msg.startsWith('REJECTED')) {
      _protocolMismatch = true;
      _isAuthenticating = false;
      _authenticationTimeout?.cancel();
      _expectedServerProof = null;
      _clearSecureSession();
      _state.isAuthenticated = false;
      _updateStatus(
        'Firmware update required: protocol v3 is not available.',
      );
      _log('ERROR: Older firmware rejected protocol-v3 HELLO');
      await disconnect();
    } else if (_state.isAuthenticated && !securePayload) {
      _log('ERROR: Ignored unauthenticated plaintext application response');
    } else if (msg.startsWith('STATUS:')) {
      final fields = <String, String>{};
      for (final field in msg.substring(7).split(';')) {
        final separator = field.indexOf('=');
        if (separator > 0) {
          fields[field.substring(0, separator)] =
              field.substring(separator + 1);
        }
      }
      _state.isArmed = fields['ARMED'] == '1';
      _state.alarmTriggered = fields['ALARM'] == '1';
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
    // Parse and validate ASL://MAC/DEVICE_SECRET/DEVICE_ID.
    qrData = qrData.trim();
    if (!qrData.startsWith('ASL://')) {
      throw const FormatException('This is not an ASL device QR code.');
    }
    String rest = qrData.substring(6);
    List<String> parts = rest.split('/');
    if (parts.length == 2) {
      throw const FormatException(
        'Obsolete ASL sticker. Use the replacement three-part QR code.',
      );
    }
    if (parts.length != 3) {
      throw const FormatException('Invalid ASL QR credential format.');
    }

    String mac = parts[0];
    String deviceSecret = parts[1];
    String deviceId = parts[2];
    final validMac =
        RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$').hasMatch(mac);
    final validSecret =
        RegExp(r'^ASL-DEV-[A-Za-z0-9]{16,64}$').hasMatch(deviceSecret);
    final validId = RegExp(r'^[A-Za-z0-9-]{8,64}$').hasMatch(deviceId);
    if (!validMac || !validSecret || !validId) {
      throw const FormatException('Invalid ASL QR credential format.');
    }
    await _storage.saveDeviceSecret(mac, deviceSecret);
    await _storage.saveDeviceId(mac, deviceId);
    _deviceSecret = deviceSecret;
    _deviceId = deviceId;
    _currentMac = mac;
    _lastKnownMac = mac;
    _lastKnownSecret = deviceSecret;
    _log('> Device saved from QR: $mac, id=$deviceId');
  }

  Future<bool> isPaired() async {
    return await _storage.isPaired();
  }

  Future<String?> getPairedMac() async {
    return await _storage.getPairedMac();
  }

  Future<void> unpairAll() async {
    // Stop foreground service first
    await stopForegroundService();
    // Disconnect so ESP32 restarts advertising
    if (_state.isConnected) {
      await disconnect();
    }
    await _storage.unpairAll();
    _lastKnownMac = '';
    _lastKnownSecret = null;
    _currentMac = '';
    _deviceSecret = null;
    _deviceId = null;
    _isAuthenticating = false;
    _expectedServerProof = null;
    _clearSecureSession();
    _scannedDevices.clear();
    _aslServiceDeviceIds.clear();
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
    final key = _sessionKey;
    final deviceId = _deviceId;
    if (!_state.isAuthenticated ||
        key == null ||
        deviceId == null ||
        _currentMac.isEmpty) {
      _updateStatus('Not authenticated');
      return;
    }
    if (_isSendingSecureCommand) {
      _updateStatus('Secure command already in progress');
      return;
    }

    _isSendingSecureCommand = true;
    try {
      final sequence = _nextClientSequence;
      final envelope = await CryptoService.encryptCommand(
        plaintext: cmd,
        sessionKey: key,
        deviceId: deviceId,
        mac: _currentMac,
        sequence: sequence,
      );
      _log('> [secure] $cmd');
      await _sendPlain(envelope);
      _nextClientSequence++;
    } catch (error) {
      _updateStatus('Secure command failed');
      _log('ERROR: Secure command failed: $error');
    } finally {
      _isSendingSecureCommand = false;
    }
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
    _expectedServerProof = null;
    _clearSecureSession();
    _verificationTimeout?.cancel();
    _authenticationTimeout?.cancel();
    // Robustly preserve cache: if we know the current MAC, keep it
    if (_currentMac.isNotEmpty) {
      _lastKnownMac = _currentMac;
      if (_deviceSecret != null && _deviceSecret!.isNotEmpty) {
        _lastKnownSecret = _deviceSecret;
      }
    }
    // Preserve deviceId for the next protocol-v3 authentication.
    _state = DeviceState(
      statusMessage: _protocolMismatch
          ? 'Firmware update required: protocol v3 is not available.'
          : 'Disconnected',
    );
    _currentMac = '';
    _deviceSecret = null;
    _stateController.add(_state);

    // Start reconnect immediately if we have a known device.
    if (_lastKnownMac.isNotEmpty && !_protocolMismatch) {
      _log('> Reconnect scan starting now...');
      _startAutoScan();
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
    _verificationTimeout?.cancel();
    _authenticationTimeout?.cancel();
    _stateController.close();
    _devicesController.close();
  }
}
