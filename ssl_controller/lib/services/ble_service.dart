import 'dart:async';
import 'dart:convert';
import 'dart:io';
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
import 'event_sound_service.dart';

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
  StreamSubscription<BluetoothAdapterState>? _adapterSub;
  Timer? _verificationTimeout;
  Timer? _authenticationTimeout;
  Timer? _rebootReconnectTimer;
  DateTime? _rebootRequestedAt;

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
  String? _pairPublicKey;
  String? _pendingPairSecret;
  String? _expectedPairReceipt;
  bool _isAuthenticating = false;
  String? _expectedServerProof;
  Uint8List? _sessionKey;
  int _nextClientSequence = 1;
  int _expectedServerSequence = 1;
  bool _isSendingSecureCommand = false;
  bool _protocolMismatch = false;
  int _negotiatedMtu = 23;

  // Auto-reconnect timer
  Timer? _autoScanTimer;
  bool _isAutoScanning = false;
  bool _autoScanCycleRunning = false;
  int _autoScanGeneration = 0;
  DateTime? _autoScanStartedAt;
  int _manualScanGeneration = 0;
  bool _manualScanActive = false;
  bool _backgroundHandoff = false;
  Future<void> _lifecycleTail = Future<void>.value();
  Future<void>? _foregroundRestoreFuture;
  Future<void>? _foregroundServiceStartFuture;
  bool _foregroundWanted = true;
  bool _isBackgroundWorker = false;
  bool _justPaired = false;
  bool _isUnpairing = false;
  bool _connectionInProgress = false;
  int _automaticConnectionFailures = 0;
  String? _lastConnectionError;
  String? get lastConnectionError => _lastConnectionError;
  bool get bluetoothReady =>
      FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on;
  bool _allowNextStart = false;
  Completer<bool?>? _powerSavingReply;
  Future<void> _notificationQueue = Future<void>.value();
  final EventSoundService _sounds = EventSoundService();

  static const String targetDeviceName = 'ASL';
  static const String serviceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String rxUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String txUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';
  static const String backgroundReconnectPreferenceKey =
      'asl_background_reconnect_enabled';
  static const String allowNextStartPreferenceKey = 'asl_allow_next_start';

  Future<bool> isAllowNextStartEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getBool(allowNextStartPreferenceKey) ?? false;
  }

  Future<void> setAllowNextStartEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(allowNextStartPreferenceKey, enabled);
    _allowNextStart = enabled;
    if (!enabled) {
      _stopAutoScan();
      await _setReconnectRequested(false);
      if (_state.isConnected) await disconnect();
      await stopForegroundService();
      _updateStatus('Automatic connection and ignition authorization off');
      return;
    }
    try {
      await startForegroundService();
    } catch (_) {
      _allowNextStart = false;
      await prefs.setBool(allowNextStartPreferenceKey, false);
      rethrow;
    }
    if (_lastKnownMac.isNotEmpty) _startAutoScan();
    _updateStatus('Automatic connection and ignition authorization on');
  }

  Future<bool> isBackgroundReconnectEnabled() async {
    if (!Platform.isAndroid) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(backgroundReconnectPreferenceKey) ?? false;
  }

  Future<void> setBackgroundReconnectEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    if (!Platform.isAndroid && enabled) {
      throw UnsupportedError('Background reconnect is Android-only');
    }
    await prefs.setBool(backgroundReconnectPreferenceKey, enabled);
    if (!enabled) {
      await _setReconnectRequested(false);
      await stopForegroundService();
      return;
    }
    // Save the preference now; the worker starts when automatic connection is allowed.
    if (!await isAllowNextStartEnabled()) return;
    try {
      await startForegroundService();
      if (!await FlutterForegroundTask.isRunningService) {
        throw StateError('Android background service did not start');
      }
    } catch (_) {
      await prefs.setBool(backgroundReconnectPreferenceKey, false);
      await _setReconnectRequested(false);
      rethrow;
    }
  }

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
    if (msg.startsWith('ERROR:')) {
      _lastConnectionError = msg.substring('ERROR:'.length).trim();
      _stateController.add(_state);
    }
  }

  void _observeBluetoothAdapter() {
    _adapterSub ??= FlutterBluePlus.adapterState.listen((adapter) {
      if (adapter == BluetoothAdapterState.on) {
        _lastConnectionError = null;
        if (!_state.isConnected && !_backgroundHandoff) {
          _updateStatus(_allowNextStart
              ? 'Bluetooth ready; reconnecting...'
              : 'Bluetooth ready');
          _startAutoScan();
        }
        return;
      }
      _stopAutoScan();
      _manualScanActive = false;
      _manualScanGeneration++;
      _scannedDevices.clear();
      _aslServiceDeviceIds.clear();
      _devicesController.add([]);
      _lastConnectionError = null;
      if (_state.isConnected) _cleanup();
      _updateStatus(adapter == BluetoothAdapterState.off
          ? 'Turn on Bluetooth to connect'
          : adapter == BluetoothAdapterState.unauthorized
              ? 'Allow Bluetooth access to connect'
              : 'Waiting for Bluetooth...');
    });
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
  Future<void> initializeFromStorage({bool backgroundWorker = false}) {
    if (backgroundWorker) {
      return _initializeFromStorage(backgroundWorker: true);
    }
    _foregroundWanted = true;
    return _foregroundRestoreFuture ??= _queueLifecycle(() async {
      if (_state.isConnected && !_backgroundHandoff) return;
      await _initializeFromStorage(backgroundWorker: false);
    }).whenComplete(() => _foregroundRestoreFuture = null);
  }

  Future<void> _queueLifecycle(Future<void> Function() action) {
    final next = _lifecycleTail.then((_) => action());
    _lifecycleTail = next.catchError((Object error, StackTrace stack) {
      _log('Lifecycle transition failed: $error');
    });
    return next;
  }

  Future<void> _initializeFromStorage({required bool backgroundWorker}) async {
    _isBackgroundWorker = backgroundWorker;
    _observeBluetoothAdapter();
    _allowNextStart = await isAllowNextStartEnabled();
    _backgroundHandoff = !backgroundWorker;
    String? mac;
    String? secret;
    String? fastRemoteId;
    try {
      // The service and visible app use separate Flutter engines. Release the
      // service connection before the visible engine attempts a direct link.
      var backgroundWasAuthenticated = false;
      var backgroundHadLink = false;
      if (!backgroundWorker) {
        if (await FlutterForegroundTask.isRunningService) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          backgroundWasAuthenticated =
              prefs.getBool('asl_background_authenticated') ?? false;
          backgroundHadLink = backgroundWasAuthenticated ||
              !(prefs.getBool('asl_background_released') ?? true);
          // Ask the worker to close its GATT client before the UI opens one.
          // stopService() can return before its onDestroy disconnect completes.
          await _setReconnectRequested(false);
          FlutterForegroundTask.sendDataToTask('foreground');
          final deadline = DateTime.now().add(const Duration(seconds: 5));
          while (DateTime.now().isBefore(deadline)) {
            await prefs.reload();
            if (prefs.getBool('asl_background_released') ?? false) break;
            await Future.delayed(const Duration(milliseconds: 100));
          }
        }
        await stopForegroundService();
        await _setReconnectRequested(false);
        if (backgroundHadLink && _foregroundWanted) {
          // The Android client can report disconnected before the ESP32 has
          // finished closing its link. A new GATT client during that interval
          // can appear connected, then immediately fail service discovery.
          _updateStatus('Switching connection to app...');
          await Future.delayed(const Duration(seconds: 4));
        }
      }
      mac = await _storage.getPairedMac();
      if (mac != null && mac.isNotEmpty) {
        secret = await _storage.getDeviceSecret(mac);
        secret ??= await _storage.getPendingSecret(mac);
        final deviceId = await _storage.getDeviceId(mac);
        _pairPublicKey = await _storage.getPairingPublicKey(mac);
        _lastKnownMac = mac;
        if (secret != null && secret.isNotEmpty) {
          _lastKnownSecret = secret;
          _deviceSecret = secret;
          _log('> Memory cache initialized from storage: $mac');
        }
        if (deviceId != null && deviceId.isNotEmpty) {
          _deviceId = deviceId;
          _log('> Device ID restored: $deviceId');
        }
        if (!backgroundWorker && backgroundWasAuthenticated) {
          fastRemoteId = await _storage.getBleRemoteId(mac);
        }
      }
    } finally {
      if (backgroundWorker || _foregroundWanted) _backgroundHandoff = false;
    }
    if (!backgroundWorker && !_foregroundWanted) return;
    if (mac == null || mac.isEmpty || !_allowNextStart || _state.isConnected ||
        (backgroundWorker && (secret == null || secret.isEmpty))) {
      return;
    }
    if (fastRemoteId != null && fastRemoteId.isNotEmpty && bluetoothReady) {
      _log('> Direct reconnect after authenticated background session');
      unawaited(connect(
        BleDevice(name: targetDeviceName, deviceId: fastRemoteId, rssi: 0),
        automatic: true,
        connectionTimeout: const Duration(seconds: 5),
      ));
    } else {
      _startAutoScan();
    }
  }

  Future<void> startScan() async {
    if (!bluetoothReady) {
      _scannedDevices.clear();
      _devicesController.add([]);
      _updateStatus('Turn on Bluetooth to search');
      return;
    }
    // A manual search owns the scanner for its full timeout. Otherwise the
    // periodic reconnect scan can stop it and replace its results mid-search.
    _stopAutoScan();
    final manualGeneration = ++_manualScanGeneration;
    _manualScanActive = true;
    await FlutterBluePlus.stopScan();
    await _scanSub?.cancel();
    _scannedDevices.clear();
    _aslServiceDeviceIds.clear();
    _devicesController.add([]);
    _updateStatus('Scanning...');
    _log('> Scan started...');
    final scanStartedAt = DateTime.now();

    _scanSub = FlutterBluePlus.onScanResults.listen((results) {
      if (!_manualScanActive || manualGeneration != _manualScanGeneration) {
        return;
      }
      for (var r in results) {
        if (r.timeStamp.isBefore(scanStartedAt)) continue;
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
    try {
      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      _manualScanActive = false;
      _startAutoScan();
      rethrow;
    }
    unawaited(Future<void>.delayed(const Duration(seconds: 5), () {
      if (manualGeneration != _manualScanGeneration) return;
      _manualScanActive = false;
      if (!_state.isConnected) _startAutoScan();
    }));
    unawaited(Future<void>.delayed(const Duration(seconds: 15), () {
      if (manualGeneration != _manualScanGeneration || _state.isConnected ||
          _isAutoScanning) {
        return;
      }
      _scannedDevices.clear();
      _aslServiceDeviceIds.clear();
      _devicesController.add([]);
    }));
  }

  Future<void> stopScan() async {
    _manualScanActive = false;
    _manualScanGeneration++;
    await FlutterBluePlus.stopScan();
    await _scanSub?.cancel();
  }

  Future<void> connect(BleDevice bleDevice, {bool automatic = false,
      Duration connectionTimeout = const Duration(seconds: 35)}) async {
    if (!bluetoothReady) {
      _scannedDevices.clear();
      _devicesController.add([]);
      _updateStatus('Turn on Bluetooth to connect');
      return;
    }
    if (_connectionInProgress) return;
    _connectionInProgress = true;
    _lastConnectionError = null;
    _protocolMismatch = false;
    _clearSecureSession();
    _updateStatus('Connecting...');
    _log('> Connecting to ${bleDevice.name}...');
    _stopAutoScan(); // Stop auto-scan when manually connecting

    BluetoothDevice? connectingDevice;
    var retryAutoScan = false;
    try {
      final device = BluetoothDevice.fromId(bleDevice.deviceId);
      connectingDevice = device;

      await device.connect(autoConnect: false, mtu: null,
          timeout: connectionTimeout);
      if (_backgroundHandoff) {
        await device.disconnect();
        return;
      }
      _device = device;

      _negotiatedMtu = await device.requestMtu(517);
      _log('> BLE MTU negotiated: $_negotiatedMtu');

      _connSub?.cancel();
      _connSub = device.connectionState.listen((state) {
        if (!identical(_device, device)) return;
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
      _notificationQueue = Future<void>.value();
      // Only consume live notifications. lastValueStream can replay a secure
      // envelope from the previous session before AUTH_OK has been verified.
      _notifySub = _notifyChar!.onValueReceived.listen((value) {
        _notificationQueue = _notificationQueue.then((_) async {
          if (!identical(_device, device)) return;
          await _handleNotification(value);
        }).catchError((Object error, StackTrace stack) {
          _log('ERROR: Notification handler failed: $error');
        });
      });

      _state.isConnected = true;
      _state.isAuthenticated = false;
      _automaticConnectionFailures = 0;
      if (!_isBackgroundWorker) await _setReconnectRequested(false);
      _updateStatus('Connected - Verifying device...');
      _log('< Connected');

      // Restore credentials if this is a known pairing. The secret is never sent.
      if (_deviceId == null || _deviceId!.isEmpty) {
        _deviceId = await _storage.getDeviceId(_lastKnownMac);
      }
      if (_deviceSecret == null || _deviceSecret!.isEmpty) {
        _deviceSecret = await _storage.getDeviceSecret(_lastKnownMac);
        _deviceSecret ??= await _storage.getPendingSecret(_lastKnownMac);
      }
      // Notifications are active before the first protocol command.
      await Future.delayed(const Duration(milliseconds: 350));
      await _sendPlain(_deviceSecret == null && _pairPublicKey != null
          ? 'PAIR_HELLO'
          : 'HELLO');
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
      retryAutoScan = bluetoothReady && !_backgroundHandoff && _allowNextStart;
      if (!bluetoothReady) {
        _lastConnectionError = null;
        _scannedDevices.clear();
        _devicesController.add([]);
        _updateStatus('Turn on Bluetooth to connect');
        _log('Bluetooth turned off during connection: $e');
      } else if (automatic && retryAutoScan) {
        _automaticConnectionFailures++;
        if (_automaticConnectionFailures < 3) {
          final rebooting = _rebootRequestedAt != null &&
              DateTime.now().difference(_rebootRequestedAt!) <
                  const Duration(seconds: 12);
          _updateStatus(rebooting
              ? 'Device rebooting; reconnecting...'
              : 'Reconnecting...');
          _log('Auto connection delayed: $e; retrying');
        } else {
          _updateStatus('Connection failed: $e');
          _log('ERROR: Connection failed after '
              '$_automaticConnectionFailures automatic attempts: $e');
        }
      } else {
        _updateStatus('Connection failed: $e');
        _log('ERROR: Connection failed: $e');
      }
    } finally {
      _connectionInProgress = false;
    }
    if (retryAutoScan) _startAutoScan();
  }

  // === FOREGROUND SERVICE ===
  Future<void> startForegroundService() =>
      _foregroundServiceStartFuture ??= _startForegroundService()
          .whenComplete(() => _foregroundServiceStartFuture = null);

  Future<void> _startForegroundService() async {
    if (!await isBackgroundReconnectEnabled() ||
        !await isAllowNextStartEnabled()) {
      return;
    }
    final mac = await _storage.getPairedMac();
    if (mac == null ||
        mac.isEmpty ||
        await _storage.getDeviceSecret(mac) == null) {
      return;
    }
    if (await FlutterForegroundTask.isRunningService) {
      _log('> Foreground service already running');
      return;
    }

    _log('> Starting foreground service for background BLE reconnect');

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'asl_foreground',
        channelName: 'ASL Connection',
        channelDescription: 'Keeps ASL authenticated when the app is closed',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );

    await FlutterForegroundTask.startService(
      notificationTitle: 'ASL Controller',
      notificationText: 'Ready to reconnect when ASL is closed',
      callback: startForegroundTaskCallback,
    );

    _log('> Foreground service started');
  }

  Future<void> stopForegroundService() async {
    await _foregroundServiceStartFuture;
    if (await FlutterForegroundTask.isRunningService) {
      _log('> Stopping foreground service');
      await FlutterForegroundTask.stopService();
    }
  }

  Future<void> handoffToBackground() {
    _foregroundWanted = false;
    _backgroundHandoff = true;
    return _queueLifecycle(_performHandoffToBackground);
  }

  Future<void> _performHandoffToBackground() async {
    _stopAutoScan();
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {
      // Bluetooth may have been switched off while ASL was being backgrounded.
    }
    if (!await isBackgroundReconnectEnabled() ||
        !await isAllowNextStartEnabled()) {
      await _device?.disconnect();
      _cleanup();
      await _setReconnectRequested(false);
      await stopForegroundService();
      return;
    }
    if (_lastKnownMac.isEmpty ||
        await _storage.getDeviceSecret(_lastKnownMac) == null) {
      return;
    }
    await _device?.disconnect();
    _cleanup();
    await _setReconnectRequested(true);
    FlutterForegroundTask.sendDataToTask('background');
  }

  Future<void> stopBackgroundWorker() async {
    _backgroundHandoff = true;
    _stopAutoScan();
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {
      // The adapter may already be off.
    }
    await _device?.disconnect();
    _cleanup();
  }

  // === AUTO-RECONNECT ===
  void _startAutoScan() {
    if (!_allowNextStart) return;
    if (_backgroundHandoff) return;
    if (!bluetoothReady) return;
    if (_manualScanActive) return;
    if (_isAutoScanning) return;
    if (_lastKnownMac.isEmpty) return;
    final rebootedAt = _rebootRequestedAt;
    if (rebootedAt != null) {
      final wait = rebootedAt.add(const Duration(seconds: 3))
          .difference(DateTime.now());
      if (wait > Duration.zero) {
        _rebootReconnectTimer?.cancel();
        _updateStatus('Device rebooting; reconnecting...');
        _rebootReconnectTimer = Timer(wait, () {
          _rebootReconnectTimer = null;
          _startAutoScan();
        });
        return;
      }
    }

    _isAutoScanning = true;
    _autoScanTimer?.cancel();

    // Set up scan results listener so _scannedDevices gets populated
    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.onScanResults.listen((results) {
      final scanStartedAt = _autoScanStartedAt;
      if (scanStartedAt == null) return;
      for (var r in results) {
        if (r.timeStamp.isBefore(scanStartedAt)) continue;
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
      if (_scannedDevices.isNotEmpty) {
        _devicesController.add(List.from(_scannedDevices));
      }
    });

    // Do not wait for the first periodic tick. Start immediately, then retry
    // every four seconds only while disconnected.
    unawaited(_runAutoScanCycle());
    _autoScanTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_runAutoScanCycle());
    });
  }

  Future<void> _runAutoScanCycle() async {
    if (!bluetoothReady || _state.isConnected || !_isAutoScanning ||
        _autoScanCycleRunning) {
      return;
    }
    _autoScanCycleRunning = true;
    final generation = _autoScanGeneration;

    try {
      _scannedDevices.clear();
      _aslServiceDeviceIds.clear();
      _updateStatus('Scanning for ASL... (auto-reconnect)');
      _log('> Auto-scanning for ASL...');

      await FlutterBluePlus.stopScan();
      if (!_isAutoScanning || generation != _autoScanGeneration) return;
      _autoScanStartedAt = DateTime.now();
      await FlutterBluePlus.startScan(
        withServices: [Guid(serviceUuid)],
        timeout: const Duration(seconds: 3),
      );

      // Connect as soon as the scan listener reports a matching service rather
      // than waiting for the entire scan timeout.
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (_isAutoScanning &&
          generation == _autoScanGeneration &&
          !_state.isConnected &&
          DateTime.now().isBefore(deadline)) {
        final asl = _scannedDevices.firstWhere(
          (d) =>
              d.name == targetDeviceName &&
              _aslServiceDeviceIds.contains(d.deviceId),
          orElse: () => BleDevice(name: '', deviceId: '', rssi: 0),
        );
        if (asl.name.isNotEmpty) {
          if (!_isAutoScanning || generation != _autoScanGeneration) return;
          _log('> ASL found via auto-scan! Auto-connecting...');
          await FlutterBluePlus.stopScan();
          await connect(asl, automatic: true);
          return;
        }
        await Future.delayed(const Duration(milliseconds: 100));
      }
    } catch (error) {
      _log('Reconnect scan failed: $error');
    } finally {
      if (generation == _autoScanGeneration && !_state.isConnected &&
          _scannedDevices.isEmpty) {
        _devicesController.add([]);
      }
      if (generation == _autoScanGeneration && !_manualScanActive) {
        try {
          await FlutterBluePlus.stopScan();
        } catch (_) {
          // Bluetooth may have been switched off during the scan.
        }
      }
      _autoScanCycleRunning = false;
    }
  }

  void _stopAutoScan() {
    _isAutoScanning = false;
    _rebootReconnectTimer?.cancel();
    _rebootReconnectTimer = null;
    _autoScanStartedAt = null;
    _autoScanGeneration++;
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
      if (_pairPublicKey != null) {
        _updateStatus('Starting encrypted first pairing...');
        await _sendPlain('PAIR_HELLO');
      } else {
        _updateStatus('Scan the new public-key QR code.');
      }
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
    } else if (msg.startsWith('AUTH_OK:') || msg.startsWith('PAIR_OK:')) {
      _log('< AUTH_OK:[proof hidden]');
    } else {
      _log('< $msg');
    }

    if (msg.startsWith('PAIR_READY|')) {
      final parts = msg.split('|');
      if (parts.length != 4 ||
          _pairPublicKey == null ||
          _normalizeMac(parts[1]) != _normalizeMac(_lastKnownMac) ||
          parts[2] != _deviceId ||
          !RegExp(r'^[0-9a-f]{32}$').hasMatch(parts[3])) {
        _updateStatus('Pairing identity mismatch');
        await disconnect();
        return;
      }
      _pendingPairSecret = CryptoService.generatePairingSecret();
      _expectedPairReceipt =
          CryptoService.pairingReceipt(_pendingPairSecret!, parts[3]);
      try {
        await _storage.savePendingSecret(_lastKnownMac, _pendingPairSecret!);
        final packet = await CryptoService.encryptPairingSecret(
          secret: _pendingPairSecret!,
          publicKeyHex: _pairPublicKey!,
          challenge: parts[3],
          mac: parts[1],
          deviceId: parts[2],
        );
        if (utf8.encode(packet).length + 3 > _negotiatedMtu) {
          throw StateError('BLE MTU too small for encrypted pairing');
        }
        _updateStatus('Sending encrypted pairing secret...');
        await _sendPlain(packet);
      } catch (error) {
        _updateStatus('Encrypted pairing failed');
        _log('ERROR: Pairing encryption failed: $error');
        await disconnect();
      }
    } else if (msg.startsWith('PAIR_OK:')) {
      final receipt = msg.substring(8).toLowerCase();
      if (_pendingPairSecret == null ||
          _expectedPairReceipt == null ||
          !_constantTimeEquals(receipt, _expectedPairReceipt!)) {
        _updateStatus('Pairing confirmation failed');
        await disconnect();
        return;
      }
      await _storage.saveDeviceSecret(_lastKnownMac, _pendingPairSecret!);
      await _storage.clearPendingSecret(_lastKnownMac);
      _justPaired = true;
      _sounds.play(ASLSoundEvent.pair);
      if (!_isBackgroundWorker) {
        try {
          await startForegroundService();
        } catch (error) {
          _log('Background reconnect service unavailable: $error');
        }
      }
      _deviceSecret = _pendingPairSecret;
      _lastKnownSecret = _pendingPairSecret;
      _pendingPairSecret = null;
      _expectedPairReceipt = null;
      // A new pairing starts with automatic connection enabled. Existing
      // explicit off choices remain stored across app upgrades and restarts.
      await setAllowNextStartEnabled(true);
      _updateStatus('Paired. Authenticating...');
      await _sendPlain('HELLO');
    } else if (msg == 'PAIR_LOCKED' || msg == 'PAIR_REQUIRED') {
      _updateStatus(_pairPublicKey == null
          ? 'Remove the old pairing and scan the new public-key QR.'
          : _deviceSecret != null
              ? 'Old phone secret rejected. Scan the public-key QR again, then reset pins 13 and 14.'
              : 'Hold pins 13 and 14 for 5 seconds, then reconnect within 90 seconds.');
    } else if (msg == 'PAIR_FAIL') {
      _updateStatus('Pairing failed. Retry within the pairing window.');
    } else if (msg.startsWith('HELLO|')) {
      _verificationTimeout?.cancel();
      final parts = msg.split('|');
      if (parts.length != 4 || parts[1] != '4') {
        _protocolMismatch = true;
        _isAuthenticating = false;
        _updateStatus(
          'Firmware update required: start-control protocol v4 is not available.',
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
      storedSecret ??= await _storage.getPendingSecret(_currentMac);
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
      _rebootRequestedAt = null;
      if (_device != null && _currentMac.isNotEmpty) {
        unawaited(_storage.saveBleRemoteId(_currentMac, _device!.remoteId.str)
            .catchError((Object error) {
          _log('BLE address cache unavailable: $error');
        }));
      }
      final pendingSecret = await _storage.getPendingSecret(_currentMac);
      if (pendingSecret != null && pendingSecret == _deviceSecret) {
        await _storage.saveDeviceSecret(_currentMac, pendingSecret);
        await _storage.clearPendingSecret(_currentMac);
      }
      _updateStatus(await isAllowNextStartEnabled()
          ? 'Authenticated; automatic connection on'
          : 'Authenticated; ignition authorization off');
      _log('< Authenticated');
      if (!_justPaired) _sounds.play(ASLSoundEvent.connect);
      _justPaired = false;
    } else if (msg.startsWith('START_REQUEST:')) {
      final nonce = msg.substring('START_REQUEST:'.length);
      if (securePayload &&
          RegExp(r'^[0-9a-f]{32}$').hasMatch(nonce) &&
          await isAllowNextStartEnabled()) {
        await sendCommand('authorize_start:$nonce', automatic: true);
      }
    } else if (securePayload && msg.startsWith('POWER_SAVE:')) {
      final reply = _powerSavingReply;
      if (reply != null && !reply.isCompleted) {
        reply.complete(msg == 'POWER_SAVE:ON'
            ? true
            : msg == 'POWER_SAVE:OFF' ? false : null);
      }
    } else if (msg == 'START_AUTHORIZED') {
      _updateStatus('Ignition authorized for this cycle');
    } else if (msg == 'START_REJECTED') {
      _updateStatus('Start authorization rejected');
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
        'Firmware update required: start-control protocol v4 is not available.',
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
    // Parse ASL://MAC/DEVICE_ID/P256_PUBLIC_KEY. No shared secret is in QR.
    qrData = qrData.trim();
    if (!qrData.startsWith('ASL://')) {
      throw const FormatException('This is not an ASL device QR code.');
    }
    String rest = qrData.substring(6);
    List<String> parts = rest.split('/');
    if (parts.length != 3) {
      throw const FormatException('Invalid ASL QR credential format.');
    }

    String mac = parts[0];
    String deviceId = parts[1];
    String publicKey = parts[2];
    final validMac =
        RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$').hasMatch(mac);
    final validPublicKey = RegExp(r'^[0-9a-fA-F]{128}$').hasMatch(publicKey);
    final validId = RegExp(r'^[A-Za-z0-9-]{8,64}$').hasMatch(deviceId);
    if (!validMac || !validPublicKey || !validId) {
      throw const FormatException('Invalid ASL public-key QR format.');
    }
    await setAllowNextStartEnabled(false);
    await setBackgroundReconnectEnabled(false);
    await _storage.clearDeviceSecret(mac);
    await _storage.savePairingIdentity(mac, deviceId, publicKey.toLowerCase());
    _pairPublicKey = publicKey.toLowerCase();
    _deviceSecret = null;
    _deviceId = deviceId;
    _currentMac = mac;
    _lastKnownMac = mac;
    _lastKnownSecret = null;
    _log('> Public device identity saved from QR: $mac, id=$deviceId');
  }

  Future<bool> isPaired() async {
    return await _storage.isPaired();
  }

  Future<String?> getPairedMac() async {
    return await _storage.getPairedMac();
  }

  Future<void> unpairAll() async {
    _isUnpairing = true;
    try {
      // Stop foreground service first
      await setAllowNextStartEnabled(false);
      await setBackgroundReconnectEnabled(false);
      // Disconnect so ESP32 restarts advertising
      if (_state.isConnected) {
        await disconnect();
      }
      await _storage.unpairAll();
      _sounds.play(ASLSoundEvent.unpair);
      _lastKnownMac = '';
      _lastKnownSecret = null;
      _currentMac = '';
      _deviceSecret = null;
      _deviceId = null;
      _pairPublicKey = null;
      _pendingPairSecret = null;
      _expectedPairReceipt = null;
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
    } finally {
      _isUnpairing = false;
    }
  }

  Future<void> sendCommand(String cmd, {bool automatic = false}) async {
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
    if (!bluetoothReady || _device?.isConnected != true) {
      _log('Secure command skipped because BLE disconnected: $cmd');
      if (_state.isConnected) _cleanup();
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
      if (!bluetoothReady || _device?.isConnected != true ||
          !_state.isAuthenticated) {
        _log('Secure command canceled during disconnect: $cmd');
        return;
      }
      if (cmd == 'factoryreset') _rebootRequestedAt = DateTime.now();
      await _sendPlain(envelope);
      _nextClientSequence++;
    } catch (error) {
      final linkLost = !bluetoothReady || _device?.isConnected != true ||
          !_state.isConnected;
      if (automatic || linkLost) {
        _log('Secure command interrupted; reconnecting: $error');
      } else {
        _updateStatus('Command delivery failed; reconnecting...');
        _log('ERROR: Command delivery failed: $error');
      }
      if (_state.isConnected) unawaited(disconnect());
    } finally {
      _isSendingSecureCommand = false;
    }
  }

  Future<bool> _requestPowerSavingMode(String command) async {
    if (!_state.isConnected || !_state.isAuthenticated ||
        _sessionKey == null || _commandChar == null) {
      throw StateError('Connect and authenticate to change power saving.');
    }
    if (_powerSavingReply != null || _isSendingSecureCommand) {
      throw StateError('Another secure command is in progress.');
    }
    final reply = Completer<bool?>();
    _powerSavingReply = reply;
    try {
      await sendCommand(command);
      final enabled = await reply.future.timeout(const Duration(seconds: 5));
      if (enabled == null) {
        throw StateError('Device could not save the power setting.');
      }
      return enabled;
    } on TimeoutException {
      throw StateError('Device did not confirm the power setting.');
    } finally {
      if (identical(_powerSavingReply, reply)) _powerSavingReply = null;
    }
  }

  Future<bool> getPowerSavingMode() => _requestPowerSavingMode('sleep:status');

  Future<bool> setPowerSavingMode(bool enabled) async {
    final actual = await _requestPowerSavingMode(
        enabled ? 'sleep:on' : 'sleep:off');
    if (actual != enabled) {
      throw StateError('Device reported a different power setting.');
    }
    return actual;
  }

  // Send plaintext
  Future<void> _sendPlain(String msg) async {
    if (_commandChar == null) return;
    Uint8List bytes = Uint8List.fromList(utf8.encode(msg));
    await _commandChar!.write(bytes, withoutResponse: false);
  }

  void _cleanup() {
    final powerSavingReply = _powerSavingReply;
    if (powerSavingReply != null && !powerSavingReply.isCompleted) {
      powerSavingReply.complete(null);
    }
    final wasAuthenticated = _state.isAuthenticated;
    if (wasAuthenticated && !_backgroundHandoff && !_isUnpairing) {
      _sounds.play(ASLSoundEvent.disconnect);
    }
    _justPaired = false;
    // Clear auth flags to prevent "already in progress" leaks
    _isAuthenticating = false;
    _expectedServerProof = null;
    _pendingPairSecret = null;
    _expectedPairReceipt = null;
    _negotiatedMtu = 23;
    _clearSecureSession();
    _lastConnectionError = null;
    _scannedDevices.clear();
    _aslServiceDeviceIds.clear();
    _devicesController.add([]);
    unawaited(_notifySub?.cancel());
    unawaited(_connSub?.cancel());
    _notifySub = null;
    _connSub = null;
    _device = null;
    _commandChar = null;
    _notifyChar = null;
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
          ? 'Firmware update required: start-control protocol v4 is not available.'
          : bluetoothReady ? 'Disconnected' : 'Turn on Bluetooth to connect',
    );
    _currentMac = '';
    _deviceSecret = null;
    _stateController.add(_state);

    // Start reconnect immediately if we have a known device.
    if (_allowNextStart && _lastKnownMac.isNotEmpty &&
        !_protocolMismatch && !_backgroundHandoff) {
      _log('> Reconnect scan starting now...');
      _startAutoScan();
    }
  }

  Future<void> disconnect() async {
    _stopAutoScan();
    if (_device != null) {
      try {
        await _device!.disconnect();
      } catch (error) {
        _log('Disconnect during Bluetooth transition: $error');
      }
    }
    _cleanup();
  }

  void dispose() {
    _stopAutoScan();
    _adapterSub?.cancel();
    _manualScanActive = false;
    _manualScanGeneration++;
    _notifySub?.cancel();
    _connSub?.cancel();
    _scanSub?.cancel();
    _verificationTimeout?.cancel();
    _authenticationTimeout?.cancel();
    _stateController.close();
    _devicesController.close();
  }
}
