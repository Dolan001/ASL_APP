import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/dual_storage_service.dart';
import '../services/ble_service.dart';
import '../services/app_lock_service.dart';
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
  final AppLockService _appLock = AppLockService();
  late final Future<String?> _savedDeviceMac;
  bool _allowNextStart = false;
  bool _allowLoaded = false;
  bool _allowBusy = false;
  bool _appLockEnabled = false;
  bool _appLockLoaded = false;
  bool _appLockBusy = false;
  bool _backgroundReconnectEnabled = false;
  bool _backgroundPreferenceLoaded = false;
  bool _backgroundPreferenceBusy = false;
  bool _powerSavingEnabled = false;
  bool _powerSavingKnown = false;
  bool _powerSavingBusy = false;
  bool _authenticated = false;
  StreamSubscription? _stateSubscription;

  @override
  void initState() {
    super.initState();
    _savedDeviceMac = _storage.getPairedMac();
    _loadBackgroundPreference();
    _loadSafetyPreferences();
    _authenticated = _ble.currentState.isAuthenticated;
    _stateSubscription = _ble.stateStream.listen((state) {
      if (!mounted) return;
      final newlyAuthenticated = state.isAuthenticated && !_authenticated;
      setState(() {
        _authenticated = state.isAuthenticated;
        if (!state.isAuthenticated) _powerSavingKnown = false;
      });
      if (newlyAuthenticated) unawaited(_refreshPowerSavingMode());
    });
    if (_authenticated) unawaited(_refreshPowerSavingMode());
  }

  @override
  void dispose() {
    _stateSubscription?.cancel();
    super.dispose();
  }

  Future<void> _refreshPowerSavingMode() async {
    if (_powerSavingBusy || !_authenticated) return;
    setState(() => _powerSavingBusy = true);
    try {
      final enabled = await _ble.getPowerSavingMode();
      if (mounted && _authenticated) {
        setState(() {
          _powerSavingEnabled = enabled;
          _powerSavingKnown = true;
        });
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not read device power setting: $error'),
        ));
      }
    } finally {
      if (mounted) setState(() => _powerSavingBusy = false);
    }
  }

  Future<void> _changePowerSavingMode(bool enabled) async {
    if (enabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Enable power saving sleep?'),
          content: const Text(
            'After ignition is off for five seconds, the device will '
            'disconnect and sleep. '
            'Your phone cannot find or wake it over Bluetooth. Ignition or '
            'vibration must wake it before you can reconnect or turn this '
            'setting off.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Enable'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _powerSavingBusy = true);
    try {
      final actual = await _ble.setPowerSavingMode(enabled);
      if (mounted) setState(() => _powerSavingEnabled = actual);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not change device power setting: $error'),
        ));
      }
    } finally {
      if (mounted) setState(() => _powerSavingBusy = false);
    }
  }

  Future<void> _loadSafetyPreferences() async {
    final allow = await _ble.isAllowNextStartEnabled();
    final lock = await _appLock.isEnabled();
    if (!mounted) return;
    setState(() {
      _allowNextStart = allow;
      _allowLoaded = true;
      _appLockEnabled = lock;
      _appLockLoaded = true;
    });
  }

  Future<void> _changeAllowNextStart(bool enabled) async {
    setState(() => _allowBusy = true);
    try {
      await _ble.setAllowNextStartEnabled(enabled);
      if (!mounted) return;
      setState(() => _allowNextStart = enabled);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(enabled
            ? 'Automatic connection and ignition authorization enabled.'
            : 'Automatic connection and ignition authorization disabled. '
                'An active ignition cycle stays on.'),
      ));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not change automatic connection: $error'),
      ));
    } finally {
      if (mounted) setState(() => _allowBusy = false);
    }
  }

  Future<void> _changeAppLock(bool enabled) async {
    setState(() => _appLockBusy = true);
    try {
      if (!await _appLock.isAvailable()) {
        throw StateError('Set a phone screen lock before enabling app lock.');
      }
      if (!await _appLock.authenticate()) return;
      await _appLock.setEnabled(enabled);
      if (mounted) setState(() => _appLockEnabled = enabled);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not change app lock: $error'),
      ));
    } finally {
      if (mounted) setState(() => _appLockBusy = false);
    }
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
            'When the app is closed, it can reconnect automatically while '
            'Allow automatic connection is on. This uses more battery. If ignition is '
            'on and the phone is in range, ASL can authorize that cycle.',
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
      body: FutureBuilder<String?>(
        future: _savedDeviceMac,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }

          final mac = snapshot.data;
          final isPaired = mac != null && mac.isNotEmpty;

          return ListView(
            padding: const EdgeInsets.all(16.0),
            children: [
              const Text(
                'Current Device',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              if (!isPaired)
                const Text('No saved device. Scan a QR code to pair.',
                    style: TextStyle(color: Colors.grey))
              else
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.bluetooth_connected,
                        color: ASLColors.tealDark),
                    title: const Text('ASL Device'),
                    subtitle: Text('MAC: $mac'),
                  ),
                ),

              const SizedBox(height: 32),

              // Scan New QR Code
              ElevatedButton.icon(
                onPressed: () => _scanQR(),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan New QR Code'),
              ),

              const SizedBox(height: 24),
              SwitchListTile(
                title: const Text('Allow automatic connection'),
                subtitle: Text(isPaired
                    ? 'On: ASL reconnects and can authorize ignition. '
                        'Off: no automatic connection or ignition authorization, '
                        'even after a manual connection. '
                        'An active ignition cycle stays on.'
                    : 'Pair an ASL device first.'),
                value: _allowNextStart,
                onChanged: isPaired && _allowLoaded && !_allowBusy
                    ? _changeAllowNextStart
                    : null,
              ),
              if (Platform.isAndroid) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  title: const Text('Background reconnect'),
                  subtitle: Text(isPaired
                      ? 'Reconnect while ASL is closed only when Allow automatic '
                          'connection is on. Shows an ongoing status notification.'
                      : 'Pair an ASL device first.'),
                  value: _backgroundReconnectEnabled,
                  onChanged: isPaired &&
                          _backgroundPreferenceLoaded &&
                          !_backgroundPreferenceBusy
                      ? _changeBackgroundReconnect
                      : null,
                ),
              ],
              const SizedBox(height: 8),
              SwitchListTile(
                title: const Text('Power saving sleep'),
                subtitle: Text(_authenticated
                    ? 'Five seconds after ignition goes off, the device '
                        'disconnects and sleeps. Bluetooth cannot wake it; '
                        'ignition or vibration must.'
                    : 'Connect and authenticate to read or change this device '
                        'setting. A sleeping device requires a physical wake.'),
                value: _powerSavingEnabled,
                onChanged: isPaired && _authenticated && _powerSavingKnown &&
                        !_powerSavingBusy
                    ? _changePowerSavingMode
                    : null,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                title: const Text('Lock app with biometric or phone PIN'),
                subtitle: const Text(
                    'Require phone authentication when opening ASL. '
                    'This lock does not stop ignition authorization while '
                    'automatic connection and background reconnect are on.'),
                value: _appLockEnabled,
                onChanged: _appLockLoaded && !_appLockBusy
                    ? _changeAppLock
                    : null,
              ),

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
                'Clearing pairings removes every saved ASL secret from this phone. Each device keeps its copy until its physical pairing reset.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: _showUnpairDialog,
                icon: const Icon(Icons.delete_forever, color: Colors.white),
                label: const Text('Clear Saved Pairings'),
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
        title: const Text('Clear Saved Pairings?'),
        content: const Text(
          'This removes this phone’s secrets for the current device and any '
          'previously saved ASL devices. Each device keeps its copy until you '
          'use its physical pairing reset with ignition off. Then scan its '
          'public-key QR to pair again.\n\n'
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
                  content: Text('Saved pairings cleared'),
                  backgroundColor: Colors.red,
                ),
              );
              // Return to ControlPanelScreen (welcome page)
              Navigator.pop(context);
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Clear', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }
}
