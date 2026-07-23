import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import '../models/device_state.dart';
import 'crypto_service.dart';
import 'secure_storage_service.dart';

class BLEService {
  static final BLEService _instance = BLEService._internal();
  factory BLEService() => _instance;
  BLEService._internal();

  BluetoothDevice? _device;
  BluetoothCharacteristic? _commandChar;
  BluetoothCharacteristic? _notifyChar;
  StreamSubscription? _notifySub;
  StreamSubscription? _connSub;

  final _stateController = StreamController<DeviceState>.broadcast();
  Stream<DeviceState> get stateStream => _stateController.stream;

  DeviceState _state = DeviceState();
  DeviceState get currentState => _state;

  final _secure = SecureStorageService();
  final _crypto = CryptoService();

  static const String targetDeviceName = 'SSL';

  Future<void> scanAndConnect() async {
    _updateStatus('Scanning...');

    await FlutterBluePlus.startScan(
      timeout: const Duration(seconds: 5),
      withNames: [targetDeviceName],
    );

    FlutterBluePlus.scanResults.listen((results) async {
      for (var r in results) {
        if (r.device.platformName == targetDeviceName ||
            r.advertisementData.localName == targetDeviceName) {
          await FlutterBluePlus.stopScan();
          await _connect(r.device);
          break;
        }
      }
    });
  }

  Future<void> _connect(BluetoothDevice device) async {
    _updateStatus('Connecting...');
    try {
      await device.connect(autoConnect: false, mtu: null);
      _device = device;

      _connSub?.cancel();
      _connSub = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          _updateStatus('Disconnected');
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
        _notifySub = _notifyChar!.lastValueStream.listen(_handleNotification);
      }

      await _authenticate();
    } catch (e) {
      _updateStatus('Connection failed: \$e');
    }
  }

  Future<void> _authenticate() async {
    _updateStatus('Authenticating...');
    String? token = await _secure.getToken();
    if (token == null || token.length < 8) {
      _updateStatus('No token set (min 8 chars)');
      return;
    }

    await _send('CHALLENGE');
  }

  Future<void> _handleNotification(Uint8List value) async {
    String msg = utf8.decode(value, allowMalformed: true).trim();
    print('Notify: \$msg');

    if (msg == 'AUTH_OK') {
      _state.isConnected = true;
      _updateStatus('Connected & Authenticated');
    } else if (msg.startsWith('CHALLENGE:')) {
      String nonce = msg.substring(10).trim();
      String? token = await _secure.getToken();
      if (token != null) {
        String response = _crypto.computeResponse(nonce, token);
        await _send('RESPONSE:\$response');
      }
    } else if (msg == 'AUTH_FAIL') {
      _updateStatus('Auth failed');
      _state.alarmTriggered = true;
    } else if (msg == 'ALARM:TRIGGERED') {
      _state.alarmTriggered = true;
      _updateStatus('Alarm Triggered!');
    } else if (msg == 'ALARM:OFF') {
      _state.alarmTriggered = false;
      _updateStatus('Alarm Off');
    } else if (msg.startsWith('STATE:')) {
      _state.isArmed = msg.contains('ARMED');
    } else {
      _state.lastAction = msg;
    }

    _stateController.add(_state);
  }

  Future<void> sendCommand(String cmd) async {
    if (_commandChar == null) {
      _updateStatus('Not connected');
      return;
    }
    await _send(cmd);
    _state.lastAction = cmd;
    _stateController.add(_state);
  }

  Future<void> _send(String msg) async {
    if (_commandChar == null) return;
    Uint8List bytes = Uint8List.fromList(utf8.encode(msg + '\n'));
    await _commandChar!.write(bytes, withoutResponse: false);
  }

  void _updateStatus(String s) {
    _state.statusMessage = s;
    _stateController.add(_state);
  }

  void _cleanup() {
    _state = DeviceState();
    _stateController.add(_state);
  }

  Future<void> disconnect() async {
    if (_device != null) {
      await _device!.disconnect();
    }
    _cleanup();
  }

  void dispose() {
    _notifySub?.cancel();
    _connSub?.cancel();
    _stateController.close();
  }
}