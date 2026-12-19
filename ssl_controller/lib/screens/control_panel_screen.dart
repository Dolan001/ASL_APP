import 'dart:async';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/ble_device.dart';
import '../models/device_state.dart';
import '../services/ble_service.dart';
import '../services/ble_logger.dart';
import '../theme/asl_colors.dart';
// SecureStorageService replaced by DualStorageService in BLEService
import '../widgets/terminal_widget.dart';
import 'qr_scanner_screen.dart';
import 'settings_screen.dart';

class ControlPanelScreen extends StatefulWidget {
  const ControlPanelScreen({super.key});

  @override
  State<ControlPanelScreen> createState() => _ControlPanelScreenState();
}

class _ControlPanelScreenState extends State<ControlPanelScreen>
    with WidgetsBindingObserver {
  final BLEService _ble = BLEService();
  final BleLogger _logger = BleLogger();

  DeviceState _state = DeviceState();
  List<BleDevice> _devices = [];
  StreamSubscription? _stateSub;
  StreamSubscription? _devicesSub;

  bool _isPaired = false;
  bool _pairingStatusLoaded = false;
  String? _pairedMac;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _requestPermissions();
    _restoreForegroundConnection();
    _stateSub = _ble.stateStream.listen((state) {
      if (mounted) setState(() => _state = state);
    });
    _devicesSub = _ble.devicesStream.listen((devices) {
      if (mounted) setState(() => _devices = devices);
    });
  }

  Future<void> _restoreForegroundConnection() async {
    await _checkPairedStatus();
    await _ble.initializeFromStorage();
    if (mounted) await _ble.startForegroundService();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_restoreForegroundConnection());
    }
  }

  Future<void> _checkPairedStatus() async {
    bool paired = await _ble.isPaired();
    String? mac = await _ble.getPairedMac();
    if (mounted) {
      setState(() {
        _isPaired = paired;
        _pairingStatusLoaded = true;
        _pairedMac = mac;
      });
    }
  }

  Future<void> _requestPermissions() async {
    await Permission.bluetoothScan.request();
    await Permission.bluetoothConnect.request();
    await Permission.location.request();
    await Permission.camera.request();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stateSub?.cancel();
    _devicesSub?.cancel();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ASL Controller'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              );
              // Refresh paired status when returning from settings
              await _checkPairedStatus();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          _buildStatusBar(),
          Expanded(
            child: !_pairingStatusLoaded
                ? const Center(child: CircularProgressIndicator())
                : _state.isConnected
                    ? _buildControlsAndTerminal()
                    : _buildScanSection(),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      color: Colors.grey.shade100,
      child: Row(
        children: [
          Icon(
            _state.isConnected
                ? Icons.bluetooth_connected
                : Icons.bluetooth_disabled,
            color: _state.isConnected ? Colors.green : Colors.red,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _state.isConnected ? 'Connected' : 'Disconnected',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: _state.isConnected ? Colors.green : Colors.red,
                  ),
                ),
                if (_state.isConnected)
                  Text(
                    _state.isAuthenticated ? 'Authenticated' : 'Unauthorized',
                    style: TextStyle(
                      fontSize: 12,
                      color: _state.isAuthenticated
                          ? ASLColors.tealDark
                          : Colors.orange,
                    ),
                  ),
              ],
            ),
          ),
          if (_state.isConnected)
            TextButton.icon(
              onPressed: () => _ble.disconnect(),
              icon: const Icon(Icons.link_off, size: 18),
              label: const Text('Disconnect'),
            ),
        ],
      ),
    );
  }

  Widget _buildScanSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_isPaired)
          // === Unpaired state (first time) ===
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              children: [
                const Icon(Icons.qr_code_scanner,
                    size: 64, color: ASLColors.tealDark),
                const SizedBox(height: 16),
                const Text(
                  'Welcome to ASL Controller',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Scan the public-key QR sticker, then open pairing with pins 13 and 14.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 24),
                ElevatedButton.icon(
                  onPressed: () => _scanQR(),
                  icon: const Icon(Icons.qr_code_scanner, size: 28),
                  label: const Text('Scan QR Code',
                      style: TextStyle(fontSize: 16)),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 32, vertical: 16),
                  ),
                ),
              ],
            ),
          )
        else
          // === Paired state (normal use) ===
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(Icons.bluetooth_connected,
                        color: ASLColors.tealDark),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'ASL device saved',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            'MAC: ${_pairedMac ?? 'Unknown'}',
                            style: const TextStyle(
                                fontSize: 12, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                // Auto-scan status (always show alongside SEARCH MANUALLY)
                if (_state.statusMessage.contains('Scanning for ASL') ||
                    _state.statusMessage.contains('auto-reconnect'))
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ASLColors.tealPale,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              ASLColors.tealDark,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _state.statusMessage,
                            style: const TextStyle(color: ASLColors.tealDark),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_state.statusMessage.contains('Firmware update required'))
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.red.shade200),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.system_update, color: Colors.red.shade700),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _state.statusMessage,
                            style: TextStyle(color: Colors.red.shade700),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_state.statusMessage.isNotEmpty &&
                    _state.statusMessage != 'Disconnected' &&
                    !_state.statusMessage.contains('Scanning for ASL') &&
                    !_state.statusMessage.contains('auto-reconnect') &&
                    !_state.statusMessage.contains('Firmware update required'))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      _state.statusMessage,
                      textAlign: TextAlign.center,
                    ),
                  ),
                if (_ble.lastConnectionError != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      _ble.lastConnectionError!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.red.shade700),
                    ),
                  ),
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  onPressed: !_ble.bluetoothReady ||
                          _state.statusMessage == 'Connecting...'
                      ? null
                      : () => _ble.startScan(),
                  icon: const Icon(Icons.search),
                  label: const Text('SEARCH MANUALLY'),
                ),
              ],
            ),
          ),
        if (_devices.isEmpty &&
            _state.statusMessage == 'Scanning...' &&
            !_isPaired)
          const Padding(
            padding: EdgeInsets.all(16.0),
            child: Center(child: CircularProgressIndicator()),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: _devices.length,
            itemBuilder: (context, index) {
              final d = _devices[index];
              return ListTile(
                leading: const Icon(Icons.bluetooth),
                title: Text(d.name),
                subtitle: Text('RSSI: ${d.rssi} dBm'),
                trailing: ElevatedButton(
                  onPressed: !_ble.bluetoothReady ||
                          _state.statusMessage == 'Connecting...'
                      ? null
                      : () async {
                    await _ble.stopScan();
                    await _ble.connect(d);
                  },
                  child: const Text('Connect'),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildControlsAndTerminal() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Auth prompt if not authenticated
        if (_state.isConnected && !_state.isAuthenticated)
          Container(
            padding: const EdgeInsets.all(16),
            color: Colors.orange.shade50,
            child: Column(
              children: [
                const Icon(Icons.qr_code_scanner,
                    color: Colors.orange, size: 32),
                const SizedBox(height: 8),
                const Text(
                  'Authentication Required',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
                const SizedBox(height: 4),
                Text(
                  _state.statusMessage.contains('Pair')
                      ? _state.statusMessage
                      : _state.statusMessage.contains('Unknown')
                          ? 'Scan the public-key QR code on your ASL device box'
                          : 'Tap the Authenticate button',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 8),
                if (_state.statusMessage.contains('Unknown') ||
                    _state.statusMessage.contains('No secret') ||
                    _state.statusMessage.contains('Scan QR'))
                  ElevatedButton.icon(
                    onPressed: () => _scanQR(),
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Scan QR Code'),
                  ),
              ],
            ),
          ),
        // Control Buttons
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              if (!_state.isAuthenticated)
                _buildButton('Authenticate', Icons.vpn_key, ASLColors.teal,
                    foregroundColor: ASLColors.navy,
                    onPressed: () => _reAuth()),
              if (_state.isAuthenticated) ...[
                _buildButton('Reboot', Icons.restore, ASLColors.navy,
                    onPressed: () => _showResetConfirmation()),
                _buildButton(
                    'Alarm ON', Icons.notifications_active, Colors.green,
                    onPressed: () => _ble.sendCommand('aon')),
                _buildButton('Alarm OFF', Icons.notifications_off, Colors.red,
                    onPressed: () => _ble.sendCommand('aoff')),
              ],
            ],
          ),
        ),
        // Terminal
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(8.0),
            child: TerminalWidget(logStream: _logger.logStream),
          ),
        ),
      ],
    );
  }

  Widget _buildButton(String label, IconData icon, Color color,
      {Color foregroundColor = Colors.white, required VoidCallback onPressed}) {
    return ElevatedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        foregroundColor: foregroundColor,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
    );
  }

  Future<void> _scanQR() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const QRScannerScreen()),
    );
    if (result == true) {
      // Move directly into device discovery after saving valid credentials.
      await _checkPairedStatus();
      await _ble.startScan();
    }
  }

  Future<void> _reAuth() async {
    await _ble.authenticate();
  }

  void _showResetConfirmation() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reboot Device?'),
        content: const Text(
            'This reboots the device and keeps its pairing. To clear pairing, '
            'use the physical pairing reset on the device.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () {
              _ble.sendCommand('factoryreset');
              Navigator.pop(context);
            },
            child: const Text('Reboot', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }
}
