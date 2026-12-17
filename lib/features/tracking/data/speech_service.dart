import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Spoken run updates through the phone's text-to-speech engine (Android's
/// own, over `stride/speech`; see StrideSpeech.kt). Every call is best
/// effort: no voice, or a platform without one yet (iOS), just means silence.
class SpeechService {
  static const MethodChannel _channel = MethodChannel('stride/speech');

  /// Readies a voice for [languageTag] (e.g. "es"). Returns the tag actually
  /// in use: [languageTag], "en" if that voice isn't installed, or null if
  /// there's no speech at all.
  Future<String?> prepare(String languageTag) async {
    try {
      return await _channel.invokeMethod<String>('prepare', languageTag);
    } catch (e) {
      debugPrint('Speech unavailable: $e');
      return null;
    }
  }

  /// Queues [text] after anything already being spoken. With
  /// [headphonesOnly], nothing is said unless headphones are connected.
  /// Nothing is said either if other audio holds focus (a call, say).
  Future<void> speak(String text, {bool headphonesOnly = false}) async {
    try {
      await _channel.invokeMethod('speak', {'text': text, 'headphonesOnly': headphonesOnly});
    } catch (e) {
      debugPrint('Could not speak: $e');
    }
  }

  /// Drops anything queued.
  Future<void> stop() async {
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
  }

  /// Frees the speech engine once anything queued has been said. Called
  /// when a run ends; the next [prepare] starts it again.
  Future<void> release() async {
    try {
      await _channel.invokeMethod('release');
    } catch (_) {}
  }
}

final speechServiceProvider = Provider<SpeechService>((ref) => SpeechService());
