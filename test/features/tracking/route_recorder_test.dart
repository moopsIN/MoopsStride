import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';

// ~11.1 m per 0.0001° of latitude.
LatLng north(double meters) => LatLng(meters / 111195, 0);

void main() {
  group('RouteRecorder', () {
    test('first good fix seeds the route without distance', () {
      final r = RouteRecorder();
      expect(r.add(north(0), accuracy: 5), true);
      expect(r.points, hasLength(1));
      expect(r.distanceMeters, 0);
    });

    test('drops inaccurate and invalid fixes', () {
      final r = RouteRecorder()..add(north(0));
      expect(r.add(north(50), accuracy: 31), false);
      expect(r.add(north(50), accuracy: -1), false);
      expect(r.distanceMeters, 0);
    });

    test('ignores drift below the noise floor', () {
      final r = RouteRecorder()..add(north(0));
      expect(r.add(north(2)), false);
      expect(r.add(north(10)), true);
      expect(r.distanceMeters, closeTo(10, 0.1));
    });

    test('distance covered while paused is not counted after a gap', () {
      final r = RouteRecorder()
        ..add(north(0))
        ..add(north(100));
      r.markGap();
      expect(r.add(north(600)), true); // walked 500 m while paused
      expect(r.distanceMeters, closeTo(100, 0.5));
      r.add(north(700));
      expect(r.distanceMeters, closeTo(200, 0.5));
    });

    test('a gap fix inside the noise floor keeps the gap pending', () {
      final r = RouteRecorder(points: [north(0)], distanceMeters: 0)..markGap();
      expect(r.add(north(1)), false);
      r.add(north(300));
      expect(r.distanceMeters, 0);
    });
  });

  group('RouteRecorder edge cases', () {
    test('accuracy exactly at the limit is accepted; just over is not', () {
      final r = RouteRecorder()..add(north(0));
      expect(r.add(north(10), accuracy: RouteRecorder.maxAccuracyMeters), true);
      expect(r.add(north(20), accuracy: RouteRecorder.maxAccuracyMeters + 0.01), false);
    });

    test('missing accuracy is trusted; NaN and infinite accuracy are not', () {
      final r = RouteRecorder()..add(north(0));
      expect(r.add(north(10), accuracy: double.nan), false);
      expect(r.add(north(10), accuracy: double.infinity), false);
      expect(r.add(north(10)), true);
    });

    test('a fix exactly at the noise floor counts', () {
      final r = RouteRecorder()..add(north(0));
      expect(r.add(north(RouteRecorder.minMoveMeters + 0.01)), true);
    });

    test('repeating the same point adds nothing', () {
      final r = RouteRecorder()..add(north(0));
      for (var i = 0; i < 100; i++) {
        expect(r.add(north(0)), false);
      }
      expect(r.distanceMeters, 0);
      expect(r.points, hasLength(1));
    });

    test('slow drift below the floor never accumulates', () {
      final r = RouteRecorder()..add(north(0));
      // 2 m steps are each dropped, but they're measured from the last
      // accepted point, so walking slowly still registers once 3 m away.
      expect(r.add(north(2)), false);
      expect(r.add(north(4)), true);
      expect(r.distanceMeters, closeTo(4, 0.05));
    });

    test('a gap before any point is harmless', () {
      final r = RouteRecorder()..markGap();
      r.add(north(0));
      r.add(north(50));
      expect(r.distanceMeters, closeTo(50, 0.1));
    });

    test('points are a read-only snapshot', () {
      final r = RouteRecorder()..add(north(0));
      final snapshot = r.points;
      r.add(north(50));
      expect(snapshot, hasLength(1));
      expect(() => (snapshot as List).add(north(1)), throwsUnsupportedError);
    });

    test('crossing the antimeridian measures the short way', () {
      final r = RouteRecorder()
        ..add(const LatLng(0, 179.9999))
        ..add(const LatLng(0, -179.9999));
      expect(r.distanceMeters, closeTo(22.2, 0.5));
    });

    test('a long run keeps accurate distance', () {
      final r = RouteRecorder();
      for (var m = 0; m <= 42195; m += 5) {
        r.add(north(m.toDouble()));
      }
      expect(r.distanceMeters, closeTo(42195, 5));
    });
  });

  group('RollingSpeed', () {
    test('reflects the last minute, not the whole run', () {
      final s = RollingSpeed();
      // 10 minutes at 6 km/h (100 m/min)...
      for (var t = 0; t <= 600; t += 10) {
        s.add(t, t * 100 / 60);
      }
      // ...then a minute at 12 km/h (200 m/min).
      var d = 1000.0;
      var speed = 0.0;
      for (var t = 610; t <= 660; t += 10) {
        d += 200 / 6;
        speed = s.add(t, d);
      }
      expect(speed, closeTo(12, 0.6));
    });

    test('reads 0 with a single sample or no elapsed time', () {
      final s = RollingSpeed();
      expect(s.add(0, 0), 0);
      expect(s.add(0, 100), 0);
    });

    test('ignores a distance that went backwards', () {
      final s = RollingSpeed();
      s.add(0, 500);
      expect(s.add(10, 400), 0);
    });

    test('reset forgets old samples', () {
      final s = RollingSpeed();
      s.add(0, 0);
      s.add(60, 1000);
      s.reset();
      expect(s.add(70, 1000), 0);
    });

    test('NaN distance never produces NaN speed', () {
      final s = RollingSpeed();
      s.add(0, 0);
      expect(s.add(10, double.nan), 0);
    });

    test('reads 0 when standing still', () {
      final s = RollingSpeed();
      for (var t = 0; t <= 120; t += 10) {
        expect(s.add(t, 500), 0);
      }
    });
  });

  test('encodeRoute rounds to 6 decimals and round-trips', () {
    final json = encodeRoute([const LatLng(22.71961234567, 75.85771234567)]);
    expect(json, '[[22.719612,75.857712]]');
    expect(decodeRoute(json).single.latitude, 22.719612);
  });

  group('pause breaks', () {
    test('the first point after a gap starts a new stretch', () {
      final r = RouteRecorder()
        ..add(north(0))
        ..add(north(10))
        ..markGap()
        ..add(north(500))
        ..add(north(510));
      expect(r.breaks, [2]);
      expect(r.distanceMeters, closeTo(20, 0.1));
      final stretches = routeStretches(r.points, r.breaks);
      expect(stretches.map((s) => s.length), [2, 2]);
    });

    test('restored with its breaks', () {
      final r = RouteRecorder(points: [north(0), north(10), north(500)], distanceMeters: 10, breaks: [2]);
      expect(routeStretches(r.points, r.breaks), hasLength(2));
    });

    test('bad breaks are ignored', () {
      final points = [north(0), north(10), north(20)];
      expect(routeStretches(points, [0, 9, 1, 1]).map((s) => s.length), [1, 2]);
      expect(routeStretches(const [], const []), isEmpty);
    });
  });
}
