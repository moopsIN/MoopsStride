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
}
