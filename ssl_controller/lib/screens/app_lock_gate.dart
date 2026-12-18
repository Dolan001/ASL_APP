import 'dart:async';
import 'package:flutter/material.dart';
import '../services/app_lock_service.dart';
import '../services/ble_service.dart';

class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child});
  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  final AppLockService _lock = AppLockService();
  final BLEService _ble = BLEService();
  bool _loading = true;
  bool _enabled = false;
  bool _unlocked = false;
  bool _authenticating = false;
  bool _needsUnlock = false;
  bool _backgroundHandoffStarted = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppLockService.enabledChanges.addListener(_onPreferenceChanged);
    _loadLockSetting(initial: true);
  }

  void _onPreferenceChanged() {
    final enabled = AppLockService.enabledChanges.value;
    if (!mounted || enabled == null) return;
    setState(() {
      _enabled = enabled;
      if (!enabled) {
        _unlocked = true;
        _needsUnlock = false;
      }
    });
  }

  Future<void> _loadLockSetting({bool initial = false}) async {
    final enabled = await _lock.isEnabled();
    if (!mounted) return;
    final shouldUnlock = enabled && (initial || _needsUnlock);
    setState(() {
      _enabled = enabled;
      _loading = false;
      if (!enabled) _unlocked = true;
      if (shouldUnlock) _unlocked = false;
      _needsUnlock = false;
    });
    if (shouldUnlock) await _unlock();
  }

  Future<void> _unlock() async {
    if (_authenticating) return;
    setState(() {
      _authenticating = true;
      _error = null;
    });
    try {
      final ok = await _lock.authenticate();
      if (!mounted) return;
      setState(() {
        _unlocked = ok;
        if (!ok) _error = 'Authentication was not completed.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Use your phone biometric or screen lock to unlock.');
    } finally {
      if (mounted) setState(() => _authenticating = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        !AppLockService.promptActive) {
      if (!_backgroundHandoffStarted) {
        _backgroundHandoffStarted = true;
        unawaited(_ble.handoffToBackground());
      }
      if (_enabled) {
        _needsUnlock = true;
        if (_unlocked) setState(() => _unlocked = false);
      }
    } else if (state == AppLifecycleState.resumed) {
      _backgroundHandoffStarted = false;
      if (_needsUnlock && !_loading && !_authenticating) {
        _loadLockSetting();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppLockService.enabledChanges.removeListener(_onPreferenceChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_unlocked) return widget.child;
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_outline, size: 56),
            const SizedBox(height: 16),
            const Text('ASL Controller is locked'),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, textAlign: TextAlign.center),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _authenticating ? null : _unlock,
              child: const Text('Unlock'),
            ),
          ],
        ),
      ),
    );
  }
}
