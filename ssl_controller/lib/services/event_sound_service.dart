import 'dart:async';
import 'dart:developer' as developer;

import 'package:audioplayers/audioplayers.dart';

enum ASLSoundEvent { pair, unpair, connect, disconnect }

/// Short event tones. The Android notification channel stays silent so routine
/// status updates do not repeat a system alert. Media volume controls the tones.
class EventSoundService {
  static final EventSoundService _instance = EventSoundService._internal();
  factory EventSoundService() => _instance;
  EventSoundService._internal();

  final AudioPlayer _player = AudioPlayer();
  final Map<ASLSoundEvent, DateTime> _lastPlayed = {};
  Future<void> _pending = Future.value();

  void play(ASLSoundEvent event) {
    final now = DateTime.now();
    final previous = _lastPlayed[event];
    if (previous != null &&
        now.difference(previous) < const Duration(seconds: 5)) {
      return;
    }
    _lastPlayed[event] = now;
    _pending = _pending.then((_) async {
      try {
        await _player.stop();
        await _player.play(
          AssetSource('sounds/${event.name}.wav'),
          volume: 0.9,
          ctx: AudioContext(
            android: const AudioContextAndroid(
              contentType: AndroidContentType.sonification,
              usageType: AndroidUsageType.media,
              audioFocus: AndroidAudioFocus.none,
            ),
          ),
        );
        developer.log('Played ${event.name} sound', name: 'ASL.Sound');
      } catch (error, stack) {
        developer.log('Could not play ${event.name} sound',
            name: 'ASL.Sound', error: error, stackTrace: stack);
      }
    });
    unawaited(_pending);
  }
}
