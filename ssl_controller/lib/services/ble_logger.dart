import 'dart:async';

class BleLogger {
  static final BleLogger _instance = BleLogger._internal();
  factory BleLogger() => _instance;
  BleLogger._internal();

  final _logController = StreamController<String>.broadcast();
  Stream<String> get logStream => _logController.stream;

  final List<String> _logs = [];
  List<String> get logs => List.unmodifiable(_logs);

  void log(String message) {
    final timestamped =
        '[${DateTime.now().toIso8601String().substring(11, 19)}] $message';
    _logs.add(timestamped);
    if (_logs.length > 200) {
      _logs.removeAt(0);
    }
    _logController.add(timestamped);
  }

  void clear() {
    _logs.clear();
    _logController.add('--- Log cleared ---');
  }

  void dispose() {
    _logController.close();
  }
}
