import 'dart:math' as math;

import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/run_samples.dart';

/// Effort zones by speed, fixed and beginner-friendly. Walk ends where walk
/// detection does (6.5 km/h).
enum EffortZone {
  walk,
  jog,
  run,
  fast;

  static const double jogFromKmH = 6.5;
  static const double runFromKmH = 9;
  static const double fastFromKmH = 12;

  static EffortZone forSpeed(double kmh) {
    if (!kmh.isFinite || kmh < jogFromKmH) return EffortZone.walk;
    if (kmh < runFromKmH) return EffortZone.jog;
    if (kmh < fastFromKmH) return EffortZone.run;
    return EffortZone.fast;
  }
}

/// Time and calories spent in one zone over a whole run.
class ZoneTotal {
  final EffortZone zone;
  final int seconds;
  final double kcal;

  /// Share of the run's moving time, 0–1.
  final double timeShare;

  const ZoneTotal({required this.zone, required this.seconds, required this.kcal, required this.timeShare});
}

/// What the speed chart shows, by run length.
enum BreakdownChart {
  /// Too short for a meaningful chart: a single line instead.
  none,

  /// One bar per minute (runs from 500 m to 3 km).
  perMinute,

  /// One bar per km or mile from the splits (3 km and up, and older runs
  /// with 3+ splits).
  perSplit,
}

/// One bar of the speed chart.
class SpeedBar {
  /// 1-based: minute 1, km 1…
  final int number;
  final double speedKmH;

  /// The last minute or split, shorter than the rest.
  final bool partial;

  const SpeedBar({required this.number, required this.speedKmH, this.partial = false});
}

/// A point on the smoothed speed line over a split chart. [x] is in split
/// units (1.5 = halfway through the second km/mi).
class SpeedPoint {
  final double x;
  final double speedKmH;
  const SpeedPoint(this.x, this.speedKmH);
}

/// How steady the pace was across the bars.
enum Evenness { steady, fairlySteady, varied }

class Highlights {
  final SpeedBar fastest;
  final SpeedBar slowest;
  final Evenness evenness;
  const Highlights({required this.fastest, required this.slowest, required this.evenness});
}

/// How a run went: its speed chart, effort zones and highlights, adapted to
/// its length so short runs aren't given a busy, meaningless chart.
class RunBreakdown {
  /// Under either of these, a run gets one line instead of a chart.
  static const int shortRunSeconds = 5 * 60;
  static const double shortRunMeters = 500;

  /// From here, bars follow the splits instead of minutes.
  static const double splitChartFromMeters = 3000;

  /// Speed is averaged over about this much time first, so GPS noise doesn't
  /// show up as fake bursts.
  static const int smoothingSeconds = 15;

  /// A zone stretch shorter than this merges into its neighbours.
  static const int minZoneStretchSeconds = 30;

  /// On 500 m – 3 km runs, zones show only if 2+ zones lasted this long.
  static const int minZoneSecondsMidRun = 60;

  /// A final minute shorter than this gets no bar.
  static const int minPartialMinuteSeconds = 15;

  /// A final split shorter than this fraction of a km/mi gets no bar.
  static const double minPartialSplitFraction = 0.1;

  /// Above this the bars are uneven enough to call the pace varied.
  static const double steadyMaxVariation = 0.05;
  static const double fairlySteadyMaxVariation = 0.10;

  final BreakdownChart chart;
  final List<SpeedBar> bars;

  /// Only over split charts of runs with samples.
  final List<SpeedPoint> line;

  /// Empty when zones are hidden (short runs, older runs, or a mid-length
  /// run that stayed in one zone).
  final List<ZoneTotal> zones;

  /// Null with fewer than two full bars.
  final Highlights? highlights;

  /// For the one-line summary of a short run: the zone of its average speed.
  final EffortZone overallZone;

  /// Length of one split bar, in metres.
  final double splitUnitMeters;

  const RunBreakdown({
    required this.chart,
    this.bars = const [],
    this.line = const [],
    this.zones = const [],
    this.highlights,
    required this.overallZone,
    this.splitUnitMeters = 1000,
  });

  bool get isShort => chart == BreakdownChart.none;

  /// Whether there's anything to show beyond the short-run line.
  bool get hasChart => bars.isNotEmpty;

  factory RunBreakdown.of(ActivityModel run) {
    final overall = EffortZone.forSpeed(run.avgSpeedKmH);
    final unit = run.splitUnitMeters;
    if (run.durationSeconds < shortRunSeconds || run.distanceMeters < shortRunMeters) {
      return RunBreakdown(chart: BreakdownChart.none, overallZone: overall, splitUnitMeters: unit);
    }

    final samples = run.samples;
    final intervals = samples == null ? const <_Interval>[] : _intervals(samples);
    final hasSamples = intervals.isNotEmpty;

    final BreakdownChart chart;
    final List<SpeedBar> bars;
    var line = const <SpeedPoint>[];
    if (run.distanceMeters >= splitChartFromMeters || !hasSamples) {
      // Older runs (no samples) only get a split chart, and only with 3+ splits.
      if (!hasSamples && run.splits.length < 3) {
        return RunBreakdown(chart: BreakdownChart.perSplit, overallZone: overall, splitUnitMeters: unit);
      }
      chart = BreakdownChart.perSplit;
      bars = _splitBars(run);
      if (hasSamples) line = _speedLine(intervals, unit);
    } else {
      chart = BreakdownChart.perMinute;
      bars = _minuteBars(samples!);
    }

    var zones = hasSamples ? _zoneTotals(intervals) : const <ZoneTotal>[];
    if (chart == BreakdownChart.perMinute &&
        zones.where((z) => z.seconds >= minZoneSecondsMidRun).length < 2) {
      zones = const [];
    }

    return RunBreakdown(
      chart: chart,
      bars: bars,
      line: line,
      zones: zones,
      highlights: _highlights(bars),
      overallZone: overall,
      splitUnitMeters: unit,
    );
  }

  // ------------------------------------------------------------- internals

  static List<_Interval> _intervals(RunSamples samples) {
    final s = samples.samples;
    final raw = <_Interval>[];
    for (var i = 1; i < s.length; i++) {
      final dt = s[i].t - s[i - 1].t;
      if (dt <= 0) continue;
      raw.add(_Interval(
        start: s[i - 1].t,
        seconds: dt,
        startMeters: s[i - 1].d,
        meters: math.max(0, s[i].d - s[i - 1].d),
        kcal: math.max(0, s[i].kcal - s[i - 1].kcal),
      ));
    }
    // Smoothed speed: distance over time across the neighbours within about
    // [smoothingSeconds], centred on each interval.
    final half = smoothingSeconds / 2;
    for (var i = 0; i < raw.length; i++) {
      final mid = raw[i].start + raw[i].seconds / 2;
      var meters = 0.0, seconds = 0;
      for (var j = i; j >= 0 && mid - (raw[j].start + raw[j].seconds) < half; j--) {
        meters += raw[j].meters;
        seconds += raw[j].seconds;
      }
      for (var j = i + 1; j < raw.length && raw[j].start - mid < half; j++) {
        meters += raw[j].meters;
        seconds += raw[j].seconds;
      }
      raw[i].smoothedKmH = seconds > 0 ? meters / seconds * 3.6 : 0;
    }
    return raw;
  }

  static List<SpeedBar> _splitBars(ActivityModel run) {
    final unit = run.splitUnitMeters;
    final bars = <SpeedBar>[];
    for (final (i, split) in run.splits.indexed) {
      if (split.durationSeconds <= 0 || split.distanceMeters <= 0) continue;
      final partial = split.distanceMeters < unit - 1;
      if (partial && split.distanceMeters < unit * minPartialSplitFraction) continue;
      bars.add(SpeedBar(
        number: i + 1,
        speedKmH: split.distanceMeters / split.durationSeconds * 3.6,
        partial: partial,
      ));
    }
    return bars;
  }

  static List<SpeedBar> _minuteBars(RunSamples samples) {
    final s = samples.samples;
    final total = s.last.t;
    final bars = <SpeedBar>[];
    for (var start = 0; start < total; start += 60) {
      final end = math.min(start + 60, total);
      final seconds = end - start;
      if (seconds < 60 && seconds < minPartialMinuteSeconds) break;
      final meters = _distanceAt(s, end) - _distanceAt(s, start);
      bars.add(SpeedBar(
        number: start ~/ 60 + 1,
        speedKmH: math.max(0, meters) / seconds * 3.6,
        partial: seconds < 60,
      ));
    }
    return bars;
  }

  /// Distance at active second [t], interpolated between samples.
  static double _distanceAt(List<RunSample> s, int t) {
    if (t <= s.first.t) return s.first.d;
    if (t >= s.last.t) return s.last.d;
    var lo = 0, hi = s.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (s[mid].t <= t) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final a = s[lo], b = s[hi];
    return a.d + (b.d - a.d) * (t - a.t) / (b.t - a.t);
  }

  /// The smoothed speed against distance, thinned to at most [maxPoints].
  static List<SpeedPoint> _speedLine(List<_Interval> intervals, double unit, {int maxPoints = 120}) {
    final step = math.max(1, (intervals.length / maxPoints).ceil());
    final points = <SpeedPoint>[];
    for (var i = 0; i < intervals.length; i += step) {
      final group = intervals.sublist(i, math.min(i + step, intervals.length));
      final seconds = group.fold<int>(0, (s, x) => s + x.seconds);
      final speed = group.fold<double>(0, (s, x) => s + x.smoothedKmH * x.seconds) / seconds;
      final mid = group.first.startMeters + group.fold<double>(0, (s, x) => s + x.meters) / 2;
      points.add(SpeedPoint(mid / unit, speed));
    }
    return points;
  }

  /// Splits the run into stretches by zone, folds stretches under
  /// [minZoneStretchSeconds] into their longer neighbour, then totals per
  /// zone. Every interval lands in exactly one zone, so time and calories
  /// add up to the run's.
  static List<ZoneTotal> _zoneTotals(List<_Interval> intervals) {
    var stretches = <_Stretch>[];
    for (final x in intervals) {
      final zone = EffortZone.forSpeed(x.smoothedKmH);
      if (stretches.isNotEmpty && stretches.last.zone == zone) {
        stretches.last.add(x.seconds, x.kcal);
      } else {
        stretches.add(_Stretch(zone, x.seconds, x.kcal));
      }
    }

    while (stretches.length > 1 && stretches.any((s) => s.seconds < minZoneStretchSeconds)) {
      // Fold the shortest blip first, so a run of tiny blips settles into
      // the zones around it rather than into each other.
      var k = 0;
      for (var i = 1; i < stretches.length; i++) {
        if (stretches[i].seconds < stretches[k].seconds) k = i;
      }
      final blip = stretches[k];
      final prev = k > 0 ? stretches[k - 1] : null;
      final next = k + 1 < stretches.length ? stretches[k + 1] : null;
      final into = (next == null || (prev != null && prev.seconds >= next.seconds)) ? prev! : next;
      into.add(blip.seconds, blip.kcal);
      stretches.removeAt(k);
      stretches = _coalesce(stretches);
    }

    final total = intervals.fold<int>(0, (s, x) => s + x.seconds);
    final totals = <ZoneTotal>[];
    for (final zone in EffortZone.values) {
      final mine = stretches.where((s) => s.zone == zone);
      if (mine.isEmpty) continue;
      final seconds = mine.fold<int>(0, (s, x) => s + x.seconds);
      totals.add(ZoneTotal(
        zone: zone,
        seconds: seconds,
        kcal: mine.fold<double>(0, (s, x) => s + x.kcal),
        timeShare: total > 0 ? seconds / total : 0,
      ));
    }
    return totals;
  }

  static List<_Stretch> _coalesce(List<_Stretch> stretches) {
    final out = <_Stretch>[];
    for (final s in stretches) {
      if (out.isNotEmpty && out.last.zone == s.zone) {
        out.last.add(s.seconds, s.kcal);
      } else {
        out.add(s);
      }
    }
    return out;
  }

  static Highlights? _highlights(List<SpeedBar> bars) {
    final full = bars.where((b) => !b.partial && b.speedKmH > 0).toList();
    if (full.length < 2) return null;
    var fastest = full.first, slowest = full.first;
    for (final b in full) {
      if (b.speedKmH > fastest.speedKmH) fastest = b;
      if (b.speedKmH < slowest.speedKmH) slowest = b;
    }
    final mean = full.fold<double>(0, (s, b) => s + b.speedKmH) / full.length;
    final variance = full.fold<double>(0, (s, b) => s + math.pow(b.speedKmH - mean, 2)) / full.length;
    final variation = math.sqrt(variance) / mean;
    return Highlights(
      fastest: fastest,
      slowest: slowest,
      evenness: variation <= steadyMaxVariation
          ? Evenness.steady
          : variation <= fairlySteadyMaxVariation
              ? Evenness.fairlySteady
              : Evenness.varied,
    );
  }
}

class _Interval {
  final int start;
  final int seconds;
  final double startMeters;
  final double meters;
  final double kcal;
  double smoothedKmH = 0;

  _Interval({
    required this.start,
    required this.seconds,
    required this.startMeters,
    required this.meters,
    required this.kcal,
  });
}

class _Stretch {
  final EffortZone zone;
  int seconds;
  double kcal;
  _Stretch(this.zone, this.seconds, this.kcal);

  void add(int s, double k) {
    seconds += s;
    kcal += k;
  }
}

/// Steps per minute of moving time.
class Cadence {
  /// Slower than this, a stretch counts as standing still, unless steps
  /// were counted in it.
  static const double movingFromKmH = 1.5;

  /// Below this much moving time there's too little to go on.
  static const int minMovingSeconds = 60;

  final int stepsPerMinute;

  /// The step counter reported less than once per 10 s of moving time, so
  /// the steps (and the cadence) are rough.
  final bool approximate;

  const Cadence(this.stepsPerMinute, {this.approximate = false});

  /// Null without counted steps (no step permission, or a counter that never
  /// reported) or with under a minute of movement.
  static Cadence? of(ActivityModel run) {
    if (run.steps <= 0) return null;
    final samples = run.samples;
    var movingSeconds = run.durationSeconds;
    var approximate = false;
    if (samples != null && samples.length >= 2) {
      final s = samples.samples;
      var moving = 0, movingIntervals = 0, withSteps = 0;
      for (var i = 1; i < s.length; i++) {
        final dt = s[i].t - s[i - 1].t;
        if (dt <= 0) continue;
        final steps = s[i].steps - s[i - 1].steps;
        final kmh = (s[i].d - s[i - 1].d) / dt * 3.6;
        if (kmh < movingFromKmH && steps <= 0) continue;
        moving += dt;
        movingIntervals++;
        if (steps > 0) withSteps++;
      }
      movingSeconds = moving;
      // Samples are 5 s apart: a counter reporting at least every 10 s
      // shows steps in at least half the moving intervals.
      approximate = withSteps * 2 < movingIntervals;
    }
    if (movingSeconds < minMovingSeconds) return null;
    return Cadence((run.steps / (movingSeconds / 60)).round(), approximate: approximate);
  }
}
