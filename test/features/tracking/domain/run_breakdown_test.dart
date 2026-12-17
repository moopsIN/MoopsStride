import 'package:flutter_test/flutter_test.dart';
import 'package:stride/features/tracking/domain/run_breakdown.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/run_samples.dart';
import 'package:stride/features/tracking/models/split.dart';

import '../../../helpers/synthetic_runs.dart';

/// [run] with its totals overridden, to test the length bands at their
/// exact edges.
ActivityModel withTotals(ActivityModel run, {double? meters, int? seconds}) => ActivityModel(
      id: run.id,
      type: run.type,
      startTime: run.startTime,
      endTime: run.endTime,
      distanceMeters: meters ?? run.distanceMeters,
      durationSeconds: seconds ?? run.durationSeconds,
      avgPace: run.avgPace,
      caloriesEstimate: run.caloriesEstimate,
      routePoints: const [],
      steps: run.steps,
      splits: run.splits,
      splitUnitMeters: run.splitUnitMeters,
      samples: run.samples,
    );

ActivityModel withSamples(List<RunSample> samples, {int? steps}) => ActivityModel(
      id: 'manual',
      type: 'run',
      startTime: DateTime(2026, 12, 10, 7),
      endTime: DateTime(2026, 12, 10, 8),
      distanceMeters: samples.last.d,
      durationSeconds: samples.last.t,
      avgPace: 6,
      caloriesEstimate: samples.last.kcal,
      routePoints: const [],
      steps: steps ?? samples.last.steps,
      samples: RunSamples(samples),
    );

void main() {
  group('zones', () {
    test('fixed speed boundaries', () {
      expect(EffortZone.forSpeed(0), EffortZone.walk);
      expect(EffortZone.forSpeed(6.49), EffortZone.walk);
      expect(EffortZone.forSpeed(6.5), EffortZone.jog);
      expect(EffortZone.forSpeed(8.99), EffortZone.jog);
      expect(EffortZone.forSpeed(9), EffortZone.run);
      expect(EffortZone.forSpeed(11.99), EffortZone.run);
      expect(EffortZone.forSpeed(12), EffortZone.fast);
      expect(EffortZone.forSpeed(double.nan), EffortZone.walk);
    });
  });

  group('length bands', () {
    final base = syntheticRun([leg(900, 10)]); // 2.5 km, 15 min, with samples

    test('under 5 minutes or 500 m: no chart, one line', () {
      expect(RunBreakdown.of(withTotals(base, seconds: 299)).chart, BreakdownChart.none);
      expect(RunBreakdown.of(withTotals(base, meters: 499.9)).chart, BreakdownChart.none);
      final short = RunBreakdown.of(withTotals(base, seconds: 299));
      expect(short.isShort, isTrue);
      expect(short.bars, isEmpty);
      expect(short.zones, isEmpty);
    });

    test('from 5 minutes and 500 m: per-minute bars', () {
      expect(RunBreakdown.of(withTotals(base, seconds: 300)).chart, BreakdownChart.perMinute);
      expect(RunBreakdown.of(withTotals(base, meters: 500)).chart, BreakdownChart.perMinute);
      expect(RunBreakdown.of(withTotals(base, meters: 2999.9)).chart, BreakdownChart.perMinute);
    });

    test('from 3 km: per-split bars', () {
      expect(RunBreakdown.of(withTotals(base, meters: 3000)).chart, BreakdownChart.perSplit);
    });

    test('the short-run line reads the average speed', () {
      expect(RunBreakdown.of(syntheticRun([leg(200, 10)])).overallZone, EffortZone.run);
      expect(RunBreakdown.of(syntheticRun([leg(200, 5)])).overallZone, EffortZone.walk);
    });
  });

  group('per-minute bars', () {
    test('one per minute, with a final partial minute of 15 s or more', () {
      final b = RunBreakdown.of(syntheticRun([leg(620, 9)]));
      expect(b.bars, hasLength(11));
      expect(b.bars.last.partial, isTrue);
      expect(b.bars.first.partial, isFalse);
      for (final bar in b.bars) {
        expect(bar.speedKmH, closeTo(9, 0.01));
      }
    });

    test('a final stub under 15 s gets no bar', () {
      final b = RunBreakdown.of(syntheticRun([leg(610, 9)]));
      expect(b.bars, hasLength(10));
      expect(b.bars.every((bar) => !bar.partial), isTrue);
    });

    test('follow changes of speed minute by minute', () {
      final b = RunBreakdown.of(syntheticRun([leg(300, 6), leg(300, 12)]));
      expect(b.bars.take(5).every((bar) => (bar.speedKmH - 6).abs() < 0.01), isTrue);
      expect(b.bars.skip(5).every((bar) => (bar.speedKmH - 12).abs() < 0.01), isTrue);
    });
  });

  group('per-split bars', () {
    test('from the splits, with a smoothed line and a partial last split', () {
      final b = RunBreakdown.of(syntheticRun([leg(1500, 10)])); // 4.17 km
      expect(b.bars.map((bar) => bar.number), [1, 2, 3, 4, 5]);
      expect(b.bars.last.partial, isTrue);
      expect(b.line, isNotEmpty);
      expect(b.line.length, lessThanOrEqualTo(120));
      expect(b.line.last.x, closeTo(4.17, 0.1), reason: 'x is in split units');
    });

    test('a tiny final split (under a tenth of a unit) gets no bar', () {
      final run = oldRun(
        id: 'o',
        start: DateTime(2026, 11, 1),
        meters: 3050,
        seconds: 1100,
        splits: const [Split(1000, 360), Split(1000, 360), Split(1000, 360), Split(50, 20)],
      );
      expect(RunBreakdown.of(run).bars, hasLength(3));
    });

    test('miles users get one bar per mile', () {
      final b = RunBreakdown.of(syntheticRun([leg(1800, 10)], unitMeters: kmPerMileMeters));
      expect(b.splitUnitMeters, kmPerMileMeters);
      expect(b.bars.where((bar) => !bar.partial), hasLength(3));
    });
  });

  group('older runs (no samples)', () {
    test('get the split chart only, with 3+ splits', () {
      final run = oldRun(
        id: 'o',
        start: DateTime(2026, 11, 1),
        meters: 5000,
        seconds: 1850,
        splits: const [Split(1000, 370), Split(1000, 360), Split(1000, 380), Split(1000, 365), Split(1000, 375)],
      );
      final b = RunBreakdown.of(run);
      expect(b.chart, BreakdownChart.perSplit);
      expect(b.bars, hasLength(5));
      expect(b.line, isEmpty);
      expect(b.zones, isEmpty);
    });

    test('with fewer than 3 splits there is nothing to chart', () {
      final run = oldRun(
        id: 'o',
        start: DateTime(2026, 11, 1),
        meters: 1500,
        seconds: 600,
        splits: const [Split(1000, 400), Split(500, 200)],
      );
      final b = RunBreakdown.of(run);
      expect(b.isShort, isFalse);
      expect(b.hasChart, isFalse);
    });

    test('short ones still get the one-line summary', () {
      final run = oldRun(id: 'o', start: DateTime(2026, 11, 1), meters: 400, seconds: 180);
      expect(RunBreakdown.of(run).isShort, isTrue);
    });
  });

  group('effort zones', () {
    test('time and calories add up to the run, pauses included', () {
      final run = syntheticRun(
        [leg(600, 5), leg(600, 8), leg(400, 10.5), leg(200, 13)],
        pausesAt: [600, 1200],
      );
      final zones = RunBreakdown.of(run).zones;
      expect(zones.map((z) => z.zone), EffortZone.values);
      expect(zones.fold<int>(0, (s, z) => s + z.seconds), run.durationSeconds);
      expect(zones.fold<double>(0, (s, z) => s + z.kcal), closeTo(run.caloriesEstimate, 1e-6));
      expect(zones.fold<double>(0, (s, z) => s + z.timeShare), closeTo(1, 1e-9));
    });

    test('a single GPS spike does not show up as a fast zone', () {
      final b = RunBreakdown.of(syntheticRun([leg(1000, 8), leg(5, 30), leg(500, 8)]));
      expect(b.zones.map((z) => z.zone), [EffortZone.jog]);
    });

    test('a 20 s burst merges into the zone around it', () {
      final b = RunBreakdown.of(syntheticRun([leg(1200, 8), leg(20, 13), leg(1200, 8)]));
      expect(b.zones.map((z) => z.zone), [EffortZone.jog]);
    });

    test('a sustained 2-minute effort is its own zone', () {
      final b = RunBreakdown.of(syntheticRun([leg(1200, 8), leg(120, 13), leg(1200, 8)]));
      expect(b.zones.map((z) => z.zone), [EffortZone.jog, EffortZone.fast]);
      final fast = b.zones.firstWhere((z) => z.zone == EffortZone.fast);
      expect(fast.seconds, closeTo(120, 15));
    });

    test('3 km and up always shows zones, even just one', () {
      expect(RunBreakdown.of(syntheticRun([leg(1500, 10)])).zones.map((z) => z.zone), [EffortZone.run]);
    });

    test('500 m – 3 km shows zones only when 2+ zones lasted a minute', () {
      expect(RunBreakdown.of(syntheticRun([leg(800, 9.5)])).zones, isEmpty);
      final mixed = RunBreakdown.of(syntheticRun([leg(240, 5), leg(360, 10)])).zones;
      expect(mixed.map((z) => z.zone), [EffortZone.walk, EffortZone.run]);
    });

    test('shares are of moving time', () {
      final zones = RunBreakdown.of(syntheticRun([leg(1200, 5), leg(1200, 10)])).zones;
      expect(zones.first.timeShare, closeTo(0.5, 0.02));
    });
  });

  group('highlights', () {
    ActivityModel withSplits(List<Split> splits) => oldRun(
          id: 'h',
          start: DateTime(2026, 11, 1),
          meters: splits.fold<double>(0, (s, x) => s + x.distanceMeters),
          seconds: splits.fold<int>(0, (s, x) => s + x.durationSeconds),
          splits: splits,
        );

    test('fastest and slowest full split, and a steady pace', () {
      final h = RunBreakdown.of(withSplits(const [
        Split(1000, 370),
        Split(1000, 360),
        Split(1000, 380),
        Split(1000, 365),
        Split(1000, 372),
      ])).highlights!;
      expect(h.fastest.number, 2);
      expect(h.slowest.number, 3);
      expect(h.evenness, Evenness.steady);
    });

    test('a fast partial last split never counts as the fastest', () {
      final h = RunBreakdown.of(withSplits(const [
        Split(1000, 360),
        Split(1000, 370),
        Split(1000, 365),
        Split(500, 120),
      ])).highlights!;
      expect(h.fastest.number, 1);
    });

    test('run-walk intervals read as varied', () {
      final h = RunBreakdown.of(withSplits(const [
        Split(1000, 300),
        Split(1000, 420),
        Split(1000, 300),
        Split(1000, 420),
      ])).highlights!;
      expect(h.evenness, Evenness.varied);
    });
  });

  group('cadence', () {
    test('steps per minute of moving time', () {
      final c = Cadence.of(syntheticRun([leg(600, 10)], stepsPer5s: 14))!;
      expect(c.stepsPerMinute, 168);
      expect(c.approximate, isFalse);
    });

    test('standing still (and pauses) is not moving time', () {
      final c = Cadence.of(syntheticRun([leg(300, 10), leg(120, 0), leg(300, 10)], pausesAt: [300]))!;
      expect(c.stepsPerMinute, 168);
    });

    test('hidden without steps or with under a minute of movement', () {
      expect(Cadence.of(syntheticRun([leg(600, 10)], stepsPer5s: 0)), isNull);
      expect(Cadence.of(syntheticRun([leg(50, 10)])), isNull);
    });

    test('"about" when the counter reported less than once per 10 s', () {
      // Steps arrive every third sample (every 15 s).
      final samples = [
        for (var i = 0; i <= 120; i++) RunSample(t: i * 5, d: i * 13.9, kcal: i * 0.5, steps: (i ~/ 3) * 42),
      ];
      final c = Cadence.of(withSamples(samples))!;
      expect(c.approximate, isTrue);
      expect(c.stepsPerMinute, closeTo(168, 2));
    });

    test('runs without samples use the whole duration', () {
      final run = ActivityModel(
        id: 'old',
        type: 'run',
        startTime: DateTime(2026, 11, 1),
        endTime: DateTime(2026, 11, 1, 0, 30),
        distanceMeters: 5000,
        durationSeconds: 1800,
        avgPace: 6,
        caloriesEstimate: 300,
        routePoints: const [],
        steps: 5100,
      );
      expect(Cadence.of(run)!.stepsPerMinute, 170);
      expect(Cadence.of(run)!.approximate, isFalse);
    });
  });
}

const double kmPerMileMeters = 1609.344;
