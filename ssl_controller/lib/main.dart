import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:workmanager/workmanager.dart';
import 'screens/control_panel_screen.dart';
import 'services/background_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterBluePlus.setLogLevel(LogLevel.info);

  // Remove the legacy task that could wake/relaunch the UI. Reconnection is
  // handled only while the user-facing app is running.
  await Workmanager().initialize(callbackDispatcher);
  await Workmanager().cancelByUniqueName('aslAutoConnect');

  runApp(const SSLApp());
}

class SSLApp extends StatelessWidget {
  const SSLApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SSL Controller',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const PermissionGate(),
    );
  }
}

class PermissionGate extends StatefulWidget {
  const PermissionGate({super.key});

  @override
  State<PermissionGate> createState() => _PermissionGateState();
}

class _PermissionGateState extends State<PermissionGate> {
  bool _permissionsGranted = false;
  bool _permissionDenied = false;
  String _status = 'Requesting permissions...';

  @override
  void initState() {
    super.initState();
    _requestPermissions();
  }

  Future<void> _requestPermissions() async {
    if (mounted) {
      setState(() {
        _permissionDenied = false;
        _status = 'Requesting Bluetooth permissions...';
      });
    }

    final scan = await Permission.bluetoothScan.request();
    final connect = await Permission.bluetoothConnect.request();
    await Permission.location.request();
    await Permission.notification.request();

    final granted = scan.isGranted && connect.isGranted;
    if (!mounted) return;

    setState(() {
      _permissionsGranted = granted;
      _permissionDenied = !granted;
      _status = granted
          ? 'Permissions granted. Starting app...'
          : 'Bluetooth scan and connection permissions are required.';
    });

    if (granted) {
      await Future.delayed(const Duration(milliseconds: 300));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_permissionsGranted) {
      return const ControlPanelScreen();
    }

    return Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (!_permissionDenied) const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(_status),
            if (_permissionDenied) ...[
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _requestPermissions,
                child: const Text('Try Again'),
              ),
              const TextButton(
                onPressed: openAppSettings,
                child: Text('Open Settings'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
