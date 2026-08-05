import 'dart:async';
import 'package:flutter/material.dart';

class TerminalWidget extends StatefulWidget {
  final Stream<String> logStream;

  const TerminalWidget({super.key, required this.logStream});

  @override
  State<TerminalWidget> createState() => _TerminalWidgetState();
}

class _TerminalWidgetState extends State<TerminalWidget> {
  final List<String> _lines = [];
  final ScrollController _scrollController = ScrollController();
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.logStream.listen((line) {
      if (mounted) {
        setState(() {
          _lines.add(line);
          if (_lines.length > 200) _lines.removeAt(0);
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              _scrollController.position.maxScrollExtent,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
            );
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.shade700),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.grey.shade900,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(8)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'TERMINAL',
                  style: TextStyle(
                    color: Colors.green,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    fontFamily: 'monospace',
                  ),
                ),
                Text(
                  '${_lines.length} lines',
                  style: TextStyle(
                    color: Colors.grey.shade500,
                    fontSize: 10,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(8),
              itemCount: _lines.length,
              itemBuilder: (context, index) {
                final line = _lines[index];
                Color color = Colors.grey.shade300;
                if (line.contains('>')) color = Colors.cyan;
                if (line.contains('<')) color = Colors.yellow;
                if (line.contains('ERROR') || line.contains('FAIL')) {
                  color = Colors.red;
                }
                if (line.contains('OK') || line.contains('Authenticated')) {
                  color = Colors.green;
                }

                return Text(
                  line,
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontFamily: 'monospace',
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
