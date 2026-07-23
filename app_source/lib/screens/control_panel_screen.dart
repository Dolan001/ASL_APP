import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import '../models/device_state.dart';
import '../services/ble_service.dart';
import 'settings_screen.dart';

class ControlPanelScreen extends StatefulWidget {
  const ControlPanelScreen({super.key});

  @override
  State<ControlPanelScreen> createState() => _ControlPanelScreenState();
}

class _ControlPanelScreenState extends State<ControlPanelScreen> {
  final BLEService _ble = BLEService();
  DeviceState _state = DeviceState();
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _sub = _ble.stateStream.listen((state) {
      if (mounted) setState(() => _state = state);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('SSL Controller'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SettingsScreen()),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildStatusCard(),
            const SizedBox(height: 16),
            _buildActionButtons(),
            const SizedBox(height: 16),
            _buildAlarmBanner(),
            const SizedBox(height: 16),
            Text('Last: \${_state.lastAction}', textAlign: TextAlign.center),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          if (_state.isConnected) {
            await _ble.disconnect();
          } else {
            await _ble.scanAndConnect();
          }
        },
        child: Icon(_state.isConnected ? Icons.bluetooth_disabled : Icons.bluetooth_searching),
      ),
    );
  }

  Widget _buildStatusCard() {
    return Card(
      color: _state.isConnected ? Colors.green.shade50 : Colors.red.shade50,
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Icon(
              _state.isConnected ? Icons.bluetooth_connected : Icons.bluetooth,
              size: 48,
              color: _state.isConnected ? Colors.green : Colors.red,
            ),
            const SizedBox(height: 8),
            Text(
              _state.statusMessage,
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              _state.isArmed ? 'Status: ARMED' : 'Status: DISARMED',
              style: TextStyle(
                color: _state.isArmed ? Colors.orange : Colors.grey,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActionButtons() {
    final buttons = [
      ('arm', 'ARM', Icons.lock, Colors.orange),
      ('disarm', 'DISARM', Icons.lock_open, Colors.blue),
      ('status', 'STATUS', Icons.info, Colors.grey),
      ('panic', 'PANIC', Icons.warning, Colors.red),
    ];

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: buttons.map((b) {
        return ElevatedButton.icon(
          onPressed: _state.isConnected ? () => _ble.sendCommand(b.\$1) : null,
          icon: Icon(b.\$3),
          label: Text(b.\$2),
          style: ElevatedButton.styleFrom(
            backgroundColor: b.\$4,
            foregroundColor: Colors.white,
          ),
        );
      }).toList(),
    );
  }

  Widget _buildAlarmBanner() {
    if (!_state.alarmTriggered) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(12),
      color: Colors.red,
      child: const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.warning_amber, color: Colors.white),
          SizedBox(width: 8),
          Text(
            'ALARM TRIGGERED',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}