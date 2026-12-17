import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/run_samples.dart';
import 'package:stride/features/tracking/models/split.dart';

/// [seconds] at [kmh], as one piece of a synthetic run.
typedef Leg = ({int seconds, double kmh});

Leg leg(int seconds, double kmh) => (seconds: seconds, kmh: kmh);

/// A run recorded the way the app records one: a sample every 5 s of
/// moving time and splits of [unitMeters], built from [legs] of constant
/// speed. Calories grow with speed (any monotonic rule will do for tests);
/// steps grow by [stepsPer5s] while moving. [pausesAt] are moving seconds
/// where the runner paused: the sample there closes a stretch and the next
/// one opens a new segment, like the tracking notifier does.
ActivityModel syntheticRun(
  List<Leg> legs, {
  String id = 'synthetic',
  DateTime? start,
  double unitMeters = 1000,
  int stepsPer5s = 14,
  List<int> pausesAt = const [],
  bool withSamples = true,
  double? Function(int t)? altitude,
}) {
  final recorder = SampleRecorder();
  final splits = SplitRecorder(unitMeters);
  var t = 0;
  var d = 0.0, kcal = 0.0;
  var steps = 0;
  recorder.record(RunSample(t: 0, d: 0, kcal: 0, alt: altitude?.call(0)));
  for (final l in legs) {
    for (var s = 0; s < l.seconds; s += 5) {
      final dt = (l.seconds - s).clamp(1, 5);
      t += dt;
      d += l.kmh / 3.6 * dt;
      kcal += (1 + l.kmh * 0.1) * dt / 60 * 1.2;
      if (l.kmh > 0) steps += (stepsPer5s * dt / 5).round();
      recorder.record(RunSample(t: t, d: d, kcal: kcal, alt: altitude?.call(t), steps: steps));
      splits.update(d, t);
      if (pausesAt.contains(t)) recorder.markGap();
    }
  }
  final begin = start ?? DateTime(2026, 12, 10, 7);
  final samples = recorder.snapshot;
  return ActivityModel(
    id: id,
    type: 'run',
    startTime: begin,
    endTime: begin.add(Duration(seconds: t)),
    distanceMeters: d,
    durationSeconds: t,
    avgPace: d > 0 ? (t / 60) / (d / 1000) : 0,
    caloriesEstimate: kcal,
    routePoints: const [],
    steps: steps,
    splits: splits.finish(d, t),
    splitUnitMeters: unitMeters,
    samples: withSamples ? samples : null,
    elevationGainMeters: withSamples ? samples.elevationGain : null,
  );
}

/// A run from before 1.2: totals and splits only.
ActivityModel oldRun({
  required String id,
  required DateTime start,
  required double meters,
  required int seconds,
  List<Split> splits = const [],
}) =>
    ActivityModel(
      id: id,
      type: 'run',
      startTime: start,
      endTime: start.add(Duration(seconds: seconds)),
      distanceMeters: meters,
      durationSeconds: seconds,
      avgPace: meters > 0 ? (seconds / 60) / (meters / 1000) : 0,
      caloriesEstimate: meters / 1000 * 65,
      routePoints: const [],
      splits: splits,
    );
