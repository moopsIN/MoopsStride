import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/l10n/l10n.dart';

/// The app language for [device]: the phone's language if the app has it
/// (any Spanish or Portuguese region included), else English. Matches how
/// the app itself picks its language.
Locale appLocaleFor(Locale device) => switch (device.languageCode) {
      'es' => const Locale('es'),
      'pt' => const Locale('pt', 'BR'),
      'de' => const Locale('de'),
      _ => const Locale('en'),
    };

/// Wording and number style for text produced outside the widget tree (the
/// tracking notification and spoken updates).
class RunAnnouncer {
  final AppLocalizations l10n;
  final String decimalSeparator;

  RunAnnouncer(this.l10n, Locale locale)
      : decimalSeparator = NumberFormat.decimalPattern(locale.toString()).symbols.DECIMAL_SEP;

  factory RunAnnouncer.forLocale(Locale locale) => RunAnnouncer(lookupAppLocalizations(locale), locale);

  String _fixed(double value, int digits) {
    final text = value.toStringAsFixed(digits);
    return decimalSeparator == '.' ? text : text.replaceAll('.', decimalSeparator);
  }

  // ---------------------------------------------------------- notification

  /// Running: "3.05 km · 11.3 km/h" (or pace "3.05 km · 5'18" /km"); the
  /// notification's own chronometer shows the time, ticking for free.
  /// Paused: "Paused · 18:15 · 3.05 km", the time frozen in the text (speed
  /// is meaningless then).
  String notification({
    required int durationSeconds,
    required double distanceMeters,
    required double speedKmH,
    required bool isKm,
    required SpeedDisplay mode,
    bool paused = false,
    bool autoPaused = false,
  }) {
    final distance = '${_fixed(distanceMeters / (isKm ? 1000 : kmPerMile * 1000), 2)} ${isKm ? 'km' : 'mi'}';
    final time = formatDuration(durationSeconds);
    if (paused || autoPaused) {
      return '${autoPaused ? l10n.notificationAutoPaused : l10n.notificationPaused} · $time · $distance';
    }
    final speed = formatSpeedOrPace(speedKmH, isKm: isKm, mode: mode, decimalSeparator: decimalSeparator);
    return '$distance · $speed ${speedUnit(mode, isKm: isKm)}';
  }

  // ---------------------------------------------------------------- speech

  /// "11 minutes 4", "45 seconds", "1 hour 5 minutes".
  String spokenDuration(int totalSeconds) {
    final s = totalSeconds < 0 ? 0 : totalSeconds;
    final hours = s ~/ 3600, minutes = (s % 3600) ~/ 60, seconds = s % 60;
    if (hours > 0) {
      return minutes == 0 ? l10n.speechHours(hours) : '${l10n.speechHours(hours)} ${l10n.speechMinutes(minutes)}';
    }
    if (minutes == 0) return l10n.speechSeconds(seconds);
    return seconds == 0 ? l10n.speechMinutes(minutes) : '${l10n.speechMinutes(minutes)} $seconds';
  }

  String _spokenSpeedOrPace(double speedKmH, {required bool isKm, required SpeedDisplay mode}) {
    final perUnit = isKm ? speedKmH : speedKmH / kmPerMile;
    if (mode == SpeedDisplay.speed) {
      final value = _fixed(perUnit, 1);
      return isKm ? l10n.speechSpeedKm(value) : l10n.speechSpeedMi(value);
    }
    final pace = spokenDuration((3600 / perUnit).round());
    return isKm ? l10n.speechPaceKm(pace) : l10n.speechPaceMi(pace);
  }

  /// At each km/mi: "2 kilometres. Time 11 minutes 4. Pace 5 minutes 32 per
  /// kilometre." The pace (or speed) is that of the split just finished.
  String split({
    required int number,
    required int elapsedSeconds,
    required double splitSpeedKmH,
    required bool isKm,
    required SpeedDisplay mode,
  }) {
    final parts = [
      isKm ? l10n.speechSplitKm(number) : l10n.speechSplitMi(number),
      l10n.speechTime(spokenDuration(elapsedSeconds)),
      if (splitSpeedKmH.isFinite && splitSpeedKmH > 0.5) _spokenSpeedOrPace(splitSpeedKmH, isKm: isKm, mode: mode),
    ];
    return parts.join(' ');
  }

  /// "Finished. 5.23 kilometres in 32 minutes 5. Pace 6 minutes 8 per
  /// kilometre." (average over the run).
  String finish({
    required double distanceMeters,
    required int durationSeconds,
    required bool isKm,
    required SpeedDisplay mode,
  }) {
    final distance = _fixed(distanceMeters / (isKm ? 1000 : kmPerMile * 1000), 2);
    final duration = spokenDuration(durationSeconds);
    final avg = durationSeconds > 0 ? distanceMeters / durationSeconds * 3.6 : 0.0;
    return [
      isKm ? l10n.speechFinishedKm(distance, duration) : l10n.speechFinishedMi(distance, duration),
      if (avg > 0.5) _spokenSpeedOrPace(avg, isKm: isKm, mode: mode),
    ].join(' ');
  }

  String get paused => l10n.speechPaused;
  String get resumed => l10n.speechResumed;
}
