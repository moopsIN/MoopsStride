import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';

/// Decides when a run should pause itself (the runner stopped) and resume
/// (they're moving again). Pure: the tracking notifier feeds it the clock,
/// distance, step counter and fixes.
///
/// Standing still is hard to tell from a GPS dropout: the location service
/// sends no fixes at all while the phone isn't moving. So steps get the last
/// word: a runner whose step counter is still counting isn't stopped.
class AutoPauseDetector {
  /// Slower than this for [stopSeconds] pauses the run.
  static const double stopSpeedKmH = 1.0;
  static const int stopSeconds = 8;

  /// Without a step counter, a GPS dropout (a tunnel, trees, a poor fix)
  /// looks just like stopping, so it takes longer to decide.
  static const int stopSecondsWithoutSteps = 20;

  /// This many steps within [stopSeconds] means the runner is still moving,
  /// whatever the GPS says.
  static const int movingSteps = 5;

  /// Moving this far from where the run paused resumes it.
  static const double resumeMeters = 10;

  /// Moving faster than this for [resumeSeconds] resumes it.
  static const double resumeSpeedKmH = 3.0;
  static const int resumeSeconds = 3;

  /// Ground covered over path travelled for a speed-based resume: a runner
  /// heads somewhere (near 1), jitter goes round in circles (near 0).
  static const double minStraightness = 0.6;

  /// Steps within [resumeSeconds] that count as moving again.
  static const int resumeSteps = 4;

  final List<_Reading> _readings = [];
  final List<({DateTime at, LatLng point})> _pausedFixes = [];
  final List<({DateTime at, int steps})> _pausedSteps = [];
  LatLng? _pausePoint;

  /// False right after a manual start or resume until the runner first
  /// moves, so standing at the start line waiting for GPS doesn't pause.
  bool _armed = false;

  /// Starts watching for a stop. [armed]: true after an auto-resume (the
  /// runner is already moving), false after a start or manual resume.
  void watchForStop({required bool armed}) {
    _readings.clear();
    _armed = armed;
  }

  /// Called about once a second while running. Returns true when the run
  /// should pause now.
  bool shouldPause({required DateTime now, required double distanceMeters, required int? steps}) {
    if (_readings.isNotEmpty && distanceMeters > _readings.last.distance) _armed = true;
    _readings.add(_Reading(now, distanceMeters, steps));
    final window = steps == null ? stopSecondsWithoutSteps : stopSeconds;
    // Keep one reading at least [window] old to measure against.
    while (_readings.length > 2 && now.difference(_readings[1].at).inMilliseconds >= window * 1000) {
      _readings.removeAt(0);
    }
    if (!_armed) return false;
    final oldest = _readings.first;
    final elapsedMs = now.difference(oldest.at).inMilliseconds;
    if (elapsedMs < window * 1000) return false;

    final kmh = (distanceMeters - oldest.distance) / (elapsedMs / 1000) * 3.6;
    if (kmh >= stopSpeedKmH) return false;
    final stepsNow = steps, stepsThen = oldest.steps;
    if (stepsNow != null && stepsThen != null && stepsNow - stepsThen >= movingSteps) return false;
    return true;
  }

  /// Starts watching for movement, from where the run auto-paused.
  void watchForResume(LatLng? pausePoint) {
    _pausePoint = pausePoint;
    _pausedFixes.clear();
    _pausedSteps.clear();
  }

  /// A fix received while auto-paused. Returns true when the run should
  /// resume: [resumeMeters] from the pause point, or [resumeSpeedKmH]
  /// sustained across fixes for [resumeSeconds].
  bool onPausedFix({required DateTime now, required LatLng point, double? accuracy}) {
    if (accuracy != null && (!accuracy.isFinite || accuracy < 0 || accuracy > RouteRecorder.maxAccuracyMeters)) {
      return false;
    }
    final from = _pausePoint;
    if (from == null) {
      _pausePoint = point;
      return false;
    }
    if (haversineMeters(from, point) > resumeMeters) return true;

    _pausedFixes.add((at: now, point: point));
    _pausedFixes.removeWhere((f) => now.difference(f.at).inSeconds > resumeSeconds + 2);
    // Every step between consecutive fixes must be fast enough, over at
    // least [resumeSeconds] and 3 fixes: one jittery fix can't resume a run.
    if (_pausedFixes.length < 3) return false;
    if (now.difference(_pausedFixes.first.at).inMilliseconds < resumeSeconds * 1000) return false;
    for (var i = 1; i < _pausedFixes.length; i++) {
      final a = _pausedFixes[i - 1], b = _pausedFixes[i];
      final seconds = b.at.difference(a.at).inMilliseconds / 1000;
      if (seconds <= 0 || haversineMeters(a.point, b.point) / seconds * 3.6 < resumeSpeedKmH) return false;
    }
    // And head somewhere: jitter bouncing back and forth is fast between
    // fixes, but its path is far longer than the ground it covers.
    var path = 0.0;
    for (var i = 1; i < _pausedFixes.length; i++) {
      path += haversineMeters(_pausedFixes[i - 1].point, _pausedFixes[i].point);
    }
    final net = haversineMeters(_pausedFixes.first.point, _pausedFixes.last.point);
    return path > 0 && net / path >= minStraightness;
  }

  /// The step counter while auto-paused (about once a second). Returns true
  /// when the runner has clearly started walking or running again.
  bool onPausedSteps({required DateTime now, required int? steps}) {
    if (steps == null) return false;
    _pausedSteps.add((at: now, steps: steps));
    _pausedSteps.removeWhere((s) => now.difference(s.at).inSeconds > resumeSeconds);
    return _pausedSteps.last.steps - _pausedSteps.first.steps >= resumeSteps;
  }
}

class _Reading {
  final DateTime at;
  final double distance;
  final int? steps;
  _Reading(this.at, this.distance, this.steps);
}
