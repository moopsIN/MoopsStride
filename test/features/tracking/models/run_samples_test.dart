import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:stride/features/tracking/models/run_samples.dart';

/// A steady 10 km/h run sampled every 5 s, with optional altitudes.
List<RunSample> steady(int count, {double? Function(int i)? alt}) => [
      for (var i = 0; i < count; i++)
        RunSample(t: i * 5, d: i * 13.9, kcal: i * 0.6, alt: alt?.call(i), steps: i * 14),
    ];

void main() {
  group('encoding', () {
    test('round trips samples, altitudes and pause boundaries', () {
      final samples = RunSamples(
        [
          const RunSample(t: 0, d: 0, kcal: 0, alt: 512.4, steps: 0),
          const RunSample(t: 5, d: 14.2, kcal: 0.61, alt: null, steps: 14),
          const RunSample(t: 10, d: 29.1, kcal: 1.23, alt: 513.6, steps: 29),
        ],
        segmentStarts: [2],
      );
      final decoded = RunSamples.decode(samples.encode())!;
      expect(decoded.samples, samples.samples);
      expect(decoded.segmentStarts, [2]);
    });

    test('is compact: column arrays, whole numbers without decimals, no empty keys', () {
      final json = RunSamples([
        const RunSample(t: 0, d: 0, kcal: 0),
        const RunSample(t: 5, d: 15.04, kcal: 1.006, steps: 12),
      ]).encode();
      final m = jsonDecode(json) as Map<String, dynamic>;
      expect(m['d'], [0, 15]);
      expect(m['c'], [0, 1.01]);
      expect(m.containsKey('a'), isFalse, reason: 'no altitude at all');
      expect(m.containsKey('g'), isFalse, reason: 'no pauses');
      expect(json, isNot(contains('.0,')));
    });

    test('an hour of samples stays well under the cloud limit', () {
      final hour = RunSamples(steady(720, alt: (i) => 500 + i * 0.37));
      expect(hour.encode().length, lessThan(40000));
    });

    test('unreadable input decodes to null', () {
      expect(RunSamples.decode(null), isNull);
      expect(RunSamples.decode(42), isNull);
      expect(RunSamples.decode(''), isNull);
      expect(RunSamples.decode('not json'), isNull);
      expect(RunSamples.decode('{"t":[0,5],"d":[0],"c":[0,1],"s":[0,1]}'), isNull, reason: 'ragged');
      expect(RunSamples.decode('{"t":[0],"d":["x"],"c":[0],"s":[0]}'), isNull);
    });

    test('out-of-range pause boundaries are dropped', () {
      final decoded = RunSamples.decode('{"t":[0,5],"d":[0,1],"c":[0,1],"s":[0,1],"g":[0,1,9]}')!;
      expect(decoded.segmentStarts, [1]);
    });
  });

  group('pauses and route breaks', () {
    test('paused time and route breaks round trip; steps are left out when none', () {
      final samples = RunSamples(
        [
          const RunSample(t: 0, d: 0, kcal: 0),
          const RunSample(t: 5, d: 14, kcal: 0.5),
          const RunSample(t: 10, d: 28, kcal: 1),
        ],
        segmentStarts: [2],
        pausedBefore: [95],
        routeBreaks: [7],
      );
      final json = samples.encode();
      final m = jsonDecode(json) as Map<String, dynamic>;
      expect(m.containsKey('s'), isFalse, reason: 'no steps counted');
      expect(m['p'], [95]);
      expect(m['r'], [7]);
      final back = RunSamples.decode(json)!;
      expect(back.pausedBefore, [95]);
      expect(back.routeBreaks, [7]);
      expect(back.samples.every((s) => s.steps == 0), isTrue);
    });

    test('clock time paused before a moment of moving time', () {
      final samples = RunSamples(
        [for (var i = 0; i < 6; i++) RunSample(t: i * 5, d: i * 14.0, kcal: 0)],
        segmentStarts: [2, 4],
        pausedBefore: [60, 90],
      );
      expect(samples.pausedBeforeTime(4), 0);
      expect(samples.pausedBeforeTime(10), 60);
      expect(samples.pausedBeforeTime(19), 60);
      expect(samples.pausedBeforeTime(20), 90);
    });

    test('the recorder keeps the paused total with each new segment', () {
      final r = SampleRecorder()
        ..record(const RunSample(t: 0, d: 0, kcal: 0))
        ..markGap(pausedSeconds: 30)
        ..record(const RunSample(t: 5, d: 10, kcal: 0.4))
        ..markGap(pausedSeconds: 75)
        ..record(const RunSample(t: 10, d: 20, kcal: 0.8));
      expect(r.snapshot.segmentStarts, [1, 2]);
      expect(r.snapshot.pausedBefore, [30, 75]);
    });

    test('older files without pause times read as zero', () {
      final back = RunSamples.decode('{"t":[0,5,10],"d":[0,1,2],"c":[0,0,0],"s":[0,0,0],"g":[2]}')!;
      expect(back.pausedBefore, [0]);
      expect(back.routeBreaks, isEmpty);
    });
  });

  group('recorder', () {
    test('a sample at the same second replaces the last; earlier ones are ignored', () {
      final r = SampleRecorder()
        ..record(const RunSample(t: 0, d: 0, kcal: 0))
        ..record(const RunSample(t: 5, d: 14, kcal: 0.5))
        ..record(const RunSample(t: 5, d: 15, kcal: 0.7))
        ..record(const RunSample(t: 3, d: 9, kcal: 0.2));
      expect(r.snapshot.samples.map((s) => s.d), [0, 15]);
      expect(r.snapshot.samples.last.kcal, 0.7);
    });

    test('a gap marks the next new sample as a segment start', () {
      final r = SampleRecorder()
        ..record(const RunSample(t: 0, d: 0, kcal: 0))
        ..record(const RunSample(t: 5, d: 14, kcal: 0.5))
        ..markGap()
        ..record(const RunSample(t: 5, d: 14, kcal: 0.5)) // same second: replaces, no segment yet
        ..record(const RunSample(t: 10, d: 28, kcal: 1));
      expect(r.snapshot.segmentStarts, [2]);
    });

    test('a gap before any sample is ignored', () {
      final r = SampleRecorder()
        ..markGap()
        ..record(const RunSample(t: 0, d: 0, kcal: 0));
      expect(r.snapshot.segmentStarts, isEmpty);
    });

    test('continuing from a checkpoint starts a new segment', () {
      final previous = RunSamples(steady(3));
      final r = SampleRecorder.from(previous)..record(const RunSample(t: 20, d: 60, kcal: 2));
      expect(r.length, 4);
      expect(r.snapshot.segmentStarts, [3]);
    });
  });

  group('thinning', () {
    test('keeps every n-th sample and the last, so totals survive', () {
      final full = RunSamples(steady(101));
      final thin = full.thinned(10);
      expect(thin.length, 11);
      expect(thin.samples.first, full.samples.first);
      expect(thin.samples.last, full.samples.last);
    });

    test('keeps both sides of every pause and remaps the boundaries', () {
      final full = RunSamples(steady(50), segmentStarts: [23]);
      final thin = full.thinned(10);
      final start = thin.segmentStarts.single;
      expect(thin.samples[start], full.samples[23]);
      expect(thin.samples[start - 1], full.samples[22]);
    });

    test('a step of 1, or a tiny run, is left alone', () {
      final full = RunSamples(steady(30));
      expect(identical(full.thinned(1), full), isTrue);
      final tiny = RunSamples(steady(2));
      expect(identical(tiny.thinned(10), tiny), isTrue);
    });
  });

  group('elevation gain', () {
    test('null when no sample has an altitude', () {
      expect(RunSamples(steady(20)).elevationGain, isNull);
      expect(RunSamples(const []).elevationGain, isNull);
    });

    test('flat ground with GPS noise (±2 m) adds nothing', () {
      final rnd = math.Random(7);
      final noisy = RunSamples(steady(720, alt: (_) => 300 + (rnd.nextDouble() * 4 - 2)));
      expect(noisy.elevationGain, lessThan(1));
    });

    test('a steady 50 m climb counts nearly all of it, even with noise', () {
      final rnd = math.Random(3);
      // 0.25 m per sample over 200 samples, then flat at the top.
      final climb = RunSamples(steady(300,
          alt: (i) => 100 + math.min(i, 200) * 0.25 + (rnd.nextDouble() * 3 - 1.5)));
      // The dead band can leave up to 3 m uncounted at the top.
      expect(climb.elevationGain, inInclusiveRange(45, 51));
    });

    test('only climbs count, not descents', () {
      // Up 30 m, down 30 m, up 30 m.
      double alt(int i) {
        final phase = i ~/ 60, x = (i % 60) * 0.5;
        return 200 + (phase == 1 ? 30 - x : x);
      }

      final hills = RunSamples(steady(180, alt: alt));
      expect(hills.elevationGain, inInclusiveRange(52, 60));
    });

    test('a pause restarts the reference, so moving while paused adds nothing', () {
      final samples = [
        ...steady(20, alt: (_) => 100),
        for (var i = 20; i < 40; i++) RunSample(t: i * 5, d: i * 13.9, kcal: i * 0.6, alt: 160),
      ];
      expect(RunSamples(samples, segmentStarts: [20]).elevationGain, 0);
      expect(RunSamples(samples).elevationGain, greaterThan(50), reason: 'without the boundary');
    });

    test('samples without altitude are skipped, not read as zero', () {
      final patchy = RunSamples(steady(60, alt: (i) => i.isEven ? 250 : null));
      expect(patchy.elevationGain, 0);
    });
  });
}
