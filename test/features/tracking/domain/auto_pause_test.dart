import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/domain/auto_pause.dart';

final t0 = DateTime(2026, 12, 17, 7);
DateTime at(num seconds) => t0.add(Duration(milliseconds: (seconds * 1000).round()));

/// [meters] north of the start.
LatLng north(double meters) => LatLng(meters / 111195, 0);

void main() {
  group('pausing', () {
    test('pauses 8 s after the runner stops (step counter quiet)', () {
      final d = AutoPauseDetector()..watchForStop(armed: false);
      int? pausedAt;
      for (var t = 0; t <= 40 && pausedAt == null; t++) {
        final meters = (t <= 20 ? t : 20) * 3.0; // 10.8 km/h, then stopped
        final steps = 1000 + (t <= 20 ? t * 3 : 60);
        if (d.shouldPause(now: at(t), distanceMeters: meters, steps: steps)) pausedAt = t;
      }
      expect(pausedAt, 28);
    });

    test('without a step counter it waits 20 s, as a dropout looks the same', () {
      final d = AutoPauseDetector()..watchForStop(armed: false);
      int? pausedAt;
      for (var t = 0; t <= 60 && pausedAt == null; t++) {
        final meters = (t <= 20 ? t : 20) * 3.0;
        if (d.shouldPause(now: at(t), distanceMeters: meters, steps: null)) pausedAt = t;
      }
      // At 39 s: 3 m in the last 20 s, under 1 km/h.
      expect(pausedAt, 39);
    });

    test('a slow walk (route growing in 3.4 m steps) never pauses', () {
      final d = AutoPauseDetector()..watchForStop(armed: false);
      for (var t = 0; t <= 120; t++) {
        final meters = 3.4 * (t ~/ 4); // about 3 km/h
        expect(d.shouldPause(now: at(t), distanceMeters: meters, steps: null), isFalse, reason: 't=$t');
      }
    });

    test('standing at the start line waiting for GPS does not pause', () {
      final d = AutoPauseDetector()..watchForStop(armed: false);
      for (var t = 0; t <= 60; t++) {
        expect(d.shouldPause(now: at(t), distanceMeters: 0, steps: null), isFalse);
      }
    });

    test('after an auto-resume it is armed straight away', () {
      final d = AutoPauseDetector()..watchForStop(armed: true);
      var paused = false;
      for (var t = 0; t <= 8; t++) {
        paused = d.shouldPause(now: at(t), distanceMeters: 100, steps: 500);
      }
      expect(paused, isTrue);
    });

    test('a GPS dropout while the step counter is counting does not pause', () {
      final d = AutoPauseDetector()..watchForStop(armed: false);
      for (var t = 0; t <= 60; t++) {
        final meters = (t <= 10 ? t : 10) * 3.0; // fixes stop at 10 s
        expect(d.shouldPause(now: at(t), distanceMeters: meters, steps: 1000 + t * 3), isFalse, reason: 't=$t');
      }
    });

    test('a stopped runner shuffling a step or two still pauses', () {
      final d = AutoPauseDetector()..watchForStop(armed: false);
      var paused = false;
      for (var t = 0; t <= 30 && !paused; t++) {
        final meters = (t <= 10 ? t : 10) * 3.0;
        final steps = t <= 10 ? 1000 + t * 3 : 1030 + (t > 14 ? 2 : 0); // 2 steps after stopping
        paused = d.shouldPause(now: at(t), distanceMeters: meters, steps: steps);
      }
      expect(paused, isTrue);
    });
  });

  group('resuming', () {
    AutoPauseDetector pausedAt(LatLng point) => AutoPauseDetector()..watchForResume(point);

    test('moving more than 10 m from the pause point', () {
      final d = pausedAt(north(0));
      expect(d.onPausedFix(now: at(1), point: north(6), accuracy: 5), isFalse);
      expect(d.onPausedFix(now: at(2), point: north(10.5), accuracy: 5), isTrue);
    });

    test('moving faster than 3 km/h for 3 s, before reaching 10 m', () {
      final d = pausedAt(north(0));
      // 1 m/s (3.6 km/h).
      expect(d.onPausedFix(now: at(0), point: north(1), accuracy: 5), isFalse);
      expect(d.onPausedFix(now: at(1), point: north(2), accuracy: 5), isFalse);
      expect(d.onPausedFix(now: at(2), point: north(3), accuracy: 5), isFalse, reason: 'only 2 s so far');
      expect(d.onPausedFix(now: at(3), point: north(4), accuracy: 5), isTrue);
    });

    test('jitter bouncing around the pause point does not resume', () {
      final d = pausedAt(north(0));
      for (var t = 0; t < 12; t++) {
        expect(d.onPausedFix(now: at(t), point: north(t.isEven ? 4 : -4), accuracy: 8), isFalse, reason: 't=$t');
      }
    });

    test('inaccurate fixes are ignored', () {
      final d = pausedAt(north(0));
      expect(d.onPausedFix(now: at(1), point: north(50), accuracy: 60), isFalse);
    });

    test('steps starting again resume', () {
      final d = pausedAt(north(0));
      expect(d.onPausedSteps(now: at(0), steps: 500), isFalse);
      expect(d.onPausedSteps(now: at(1), steps: 501), isFalse);
      expect(d.onPausedSteps(now: at(2), steps: 504), isTrue);
    });

    test('without a step counter, steps never resume', () {
      expect(pausedAt(north(0)).onPausedSteps(now: at(0), steps: null), isFalse);
    });
  });
}
