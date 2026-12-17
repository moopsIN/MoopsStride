import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

class LocationFix {
  final double latitude;
  final double longitude;
  final double? accuracy;

  /// Metres, or null when the fix has none (Android `hasAltitude` false,
  /// or a platform that doesn't send it yet, like iOS).
  final double? altitude;
  final DateTime timestamp;

  LocationFix({
    required this.latitude,
    required this.longitude,
    this.accuracy,
    this.altitude,
    required this.timestamp,
  });

  factory LocationFix.fromMap(Map<dynamic, dynamic> map) {
    final altitude = map['hasAltitude'] == false ? null : (map['altitude'] as num?)?.toDouble();
    return LocationFix(
      latitude: map['latitude'] as double,
      longitude: map['longitude'] as double,
      accuracy: map['accuracy'] as double?,
      altitude: altitude != null && altitude.isFinite ? altitude : null,
      timestamp: DateTime.fromMillisecondsSinceEpoch(map['timestamp'] as int),
    );
  }
}

class NativeLocationService {
  static const MethodChannel _methodChannel = MethodChannel('stride/location/methods');
  static const EventChannel _eventChannel = EventChannel('stride/location/events');

  /// While-in-use is all tracking needs: the run is always started from the
  /// app, and the foreground service keeps location flowing when the screen
  /// is off. No background ("all the time") location is requested.
  Future<bool> requestPermission() async {
    final status = await Permission.locationWhenInUse.request();
    return status.isGranted;
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return result ?? true;
    } catch (e) {
      return true;
    }
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    try {
      await _methodChannel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (e) {
      // Ignore
    }
  }

  Future<bool> startService() async {
    try {
      await _methodChannel.invokeMethod('start');
      return true;
    } catch (e) {
      return false;
    }
  }

  /// Shows [text] (live stats) in the tracking notification; null restores
  /// the default wording. While [running], the system ticks the time on its
  /// own from [elapsed], so [text] only needs to change now and then. Best
  /// effort: a missed update is harmless.
  /// [title] follows the app's language, which may differ from the phone's
  /// (Android's own strings would follow the phone).
  Future<void> updateNotification(
    String? text, {
    String? title,
    Duration elapsed = Duration.zero,
    bool running = false,
  }) async {
    try {
      await _methodChannel.invokeMethod('updateNotification', {
        'title': title,
        'text': text,
        'elapsedMs': elapsed.inMilliseconds,
        'running': running,
      });
    } catch (_) {}
  }

  Future<void> stopService() async {
    try {
      await _methodChannel.invokeMethod('stop');
    } catch (e) {
      // Already stopped/never started — nothing to clean up.
    }
  }

  Stream<LocationFix> getPositionStream() {
    return _eventChannel.receiveBroadcastStream().map((event) {
      return LocationFix.fromMap(event as Map<dynamic, dynamic>);
    });
  }

  Future<LocationFix?> getCurrentPosition() async {
    try {
      final map = await _methodChannel.invokeMethod('getCurrentPosition');
      if (map != null) {
        return LocationFix.fromMap(map as Map<dynamic, dynamic>);
      }
      return null;
    } catch (e) {
      return null;
    }
  }
}

final locationServiceProvider = Provider<NativeLocationService>((ref) {
  return NativeLocationService();
});
