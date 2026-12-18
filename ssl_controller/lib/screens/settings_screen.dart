import 'dart:io';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/dual_storage_service.dart';
import '../services/ble_service.dart';
import '../theme/asl_colors.dart';
import 'qr_scanner_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final DualStorageService _storage = DualStorageService();
  final BLEService _ble = BLEService();
  bool _backgroundReconnectEnabled = false;
  bool _backgroundPreferenceLoaded = false;
  bool _backgroundPreferenceBusy = false;

  @override
  void initState() {
    super.initState();
    _loadBackgroundPreference();
  }

  Future<void> _loadBackgroundPreference() async {
    final enabled = await _ble.isBackgroundReconnectEnabled();
    if (!mounted) return;
    setState(() {
      _backgroundReconnectEnabled = enabled;
      _backgroundPreferenceLoaded = true;
    });
  }

  Future<void> _changeBackgroundReconnect(bool enabled) async {
    if (enabled) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Enable background reconnect?'),
          content: const Text(
            'ASL will keep an Android service and notification running. '
            'When the app is closed, it will reconnect and authenticate '
            'automatically. This uses more battery. If ignition is on and '
            'your phone is in range, authentication can authorize that '
            'ignition cycle.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Not now'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Enable'),
            ),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      final notification = await Permission.notification.request();
      if (!notification.isGranted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content:
                Text('Allow notifications to enable background reconnect.'),
          ));
        }
        return;
      }
    }

    setState(() => _backgroundPreferenceBusy = true);
    try {
      await _ble.setBackgroundReconnectEnabled(enabled);
      if (!mounted) return;
      setState(() => _backgroundReconnectEnabled = enabled);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not change background reconnect: $error'),
      ));
    } finally {
      if (mounted) setState(() => _backgroundPreferenceBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: FutureBuilder<List<String>>(
        future: _storage.getAllStoredMacs(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final macs = snapshot.data!;
          final isPaired = macs.isNotEmpty;

          return ListView(
            padding: const EdgeInsets.all(16.0),
            children: [
              const Text(
                'Paired Devices',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              if (!isPaired)
                const Text('No paired devices. Scan QR code to pair.',
                    style: TextStyle(color: Colors.grey))
              else
                ...macs.map((mac) => Card(
                      child: ListTile(
                        leading: const Icon(Icons.bluetooth_connected,
                            color: ASLColors.tealDark),
                        title: const Text('ASL Device'),
                        subtitle: Text('MAC: $mac'),
                      ),
                    )),

              const SizedBox(height: 32),

              // Scan New QR Code
              ElevatedButton.icon(
                onPressed: () => _scanQR(),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan New QR Code'),
              ),

              if (Platform.isAndroid) ...[
                const SizedBox(height: 24),
                SwitchListTile(
                  title: const Text('Background reconnect'),
                  subtitle: Text(isPaired
                      ? 'Reconnect and authenticate while ASL is closed. '
                          'Shows an ongoing notification.'
                      : 'Pair an ASL device first.'),
                  value: _backgroundReconnectEnabled,
                  onChanged: isPaired &&
                          _backgroundPreferenceLoaded &&
                          !_backgroundPreferenceBusy
                      ? _changeBackgroundReconnect
                      : null,
                ),
              ],

              const SizedBox(height: 24),
              const Divider(),
              const SizedBox(height: 16),

              // Danger Zone
              const Text(
                'Danger Zone',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.red,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Unpairing removes this phone’s secret. To pair again, scan the public-key QR and physically reset pairing on the ESP32.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: isPaired ? () => _showUnpairDialog() : null,
                icon: const Icon(Icons.delete_forever, color: Colors.white),
                label: const Text('Unpair All Devices'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _scanQR() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const QRScannerScreen()),
    );
    if (result == true) {
      setState(() {});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Device identity saved. Complete pairing while the physical pairing window is open.')),
        );
        // Return to ControlPanelScreen
        Navigator.pop(context);
      }
    }
  }

  void _showUnpairDialog() {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Unpair All Devices?'),
        content: const Text(
          'This removes the secret from this phone. The ESP32 keeps its copy '
          'until you hold GPIO 13 connected to GPIO 14 for 5 seconds while '
          'ignition is off. Then scan the public-key QR and pair again.\n\n'
          'Are you sure?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              await BLEService().unpairAll();
              if (!mounted || !dialogContext.mounted) return;
              Navigator.pop(dialogContext); // Close dialog
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('All devices unpaired successfully'),
                  backgroundColor: Colors.red,
                ),
              );
              // Return to ControlPanelScreen (welcome page)
              Navigator.pop(context);
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Unpair', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }
}
