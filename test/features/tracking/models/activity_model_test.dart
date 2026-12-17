import 'package:flutter_test/flutter_test.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/run_samples.dart';

void main() {
  test('fromMap accepts ints where doubles are expected', () {
    final activity = ActivityModel.fromMap({
      'id': 'a',
      'type': 'run',
      'start_time': 1700000000000,
      'end_time': 1700000600000,
      'distance_meters': 1000,
      'duration_seconds': 600,
      'avg_pace': 6,
      'calories_estimate': 50,
      'route_polyline': '[[12, 77], [12.5, 77.25]]',
      'synced': 1,
    });

    expect(activity.distanceMeters, 1000.0);
    expect(activity.avgPace, 6.0);
    expect(activity.routePoints.length, 2);
    expect(activity.routePoints.first.latitude, 12.0);
    expect(activity.synced, true);
  });

  group('samples and elevation gain', () {
    ActivityModel run({RunSamples? samples, double? gain}) => ActivityModel(
          id: 'a',
          type: 'run',
          startTime: DateTime.fromMillisecondsSinceEpoch(1700000000000),
          endTime: DateTime.fromMillisecondsSinceEpoch(1700000600000),
          distanceMeters: 1000,
          durationSeconds: 600,
          avgPace: 10,
          caloriesEstimate: 50,
          routePoints: const [],
          samples: samples,
          elevationGainMeters: gain,
        );

    test('round trip through a database row', () {
      final samples = RunSamples(const [
        RunSample(t: 0, d: 0, kcal: 0, alt: 210),
        RunSample(t: 5, d: 12.5, kcal: 0.4, alt: 211.5, steps: 11),
      ]);
      final back = ActivityModel.fromMap(run(samples: samples, gain: 12.5).toMap());
      expect(back.samples!.samples, samples.samples);
      expect(back.elevationGainMeters, 12.5);
    });

    test('runs from before 1.2 have neither, and store nulls', () {
      final map = run().toMap();
      expect(map['samples'], isNull);
      expect(map['elevation_gain'], isNull);
      final back = ActivityModel.fromMap(map);
      expect(back.samples, isNull);
      expect(back.elevationGainMeters, isNull);
    });

    test('empty samples are stored as null', () {
      expect(run(samples: RunSamples(const [])).toMap()['samples'], isNull);
    });

    test('unreadable samples cost only the breakdown, not the run', () {
      final map = run().toMap()..['samples'] = '{broken';
      final back = ActivityModel.fromMap(map);
      expect(back.samples, isNull);
      expect(back.distanceMeters, 1000);
    });

    test('a whole elevation gain from the cloud (an int) reads as a double', () {
      final map = run().toMap()..['elevation_gain'] = 40;
      expect(ActivityModel.fromMap(map).elevationGainMeters, 40.0);
    });
  });
}
