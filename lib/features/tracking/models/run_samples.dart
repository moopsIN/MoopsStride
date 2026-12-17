import 'dart:convert';

/// One snapshot of a run in progress. Everything is cumulative from the
/// start, so any stretch of the run is the difference of two samples.
class RunSample {
  /// Active (moving) seconds since the start; paused time isn't counted.
  final int t;

  /// Distance in metres.
  final double d;

  /// Estimated calories.
  final double kcal;

  /// Altitude in metres from the latest fix, or null if there was none.
  final double? alt;

  final int steps;

  const RunSample({
    required this.t,
    required this.d,
    required this.kcal,
    this.alt,
    this.steps = 0,
  });

  @override
  bool operator ==(Object other) =>
      other is RunSample &&
      other.t == t &&
      other.d == d &&
      other.kcal == kcal &&
      other.alt == alt &&
      other.steps == steps;

  @override
  int get hashCode => Object.hash(t, d, kcal, alt, steps);

  @override
  String toString() => 'RunSample(t: $t, d: $d, kcal: $kcal, alt: $alt, steps: $steps)';
}

/// The per-run time series behind the run breakdown (speed chart, effort
/// zones, records within a run, elevation). Recorded for new runs only.
///
/// [segmentStarts] lists the indices of samples that begin a new stretch
/// after a pause. Distance and time carry straight across a pause (neither
/// counts paused time), but altitude doesn't: the runner may have moved.
class RunSamples {
  /// How often a sample is taken while active.
  static const int intervalSeconds = 5;

  /// Altitude changes smaller than this don't count towards elevation gain,
  /// so GPS altitude noise doesn't add up over a run.
  static const double elevationHysteresisMeters = 3.0;

  /// Altitude is averaged over this many samples (about 25 s) first.
  static const int elevationSmoothingSamples = 5;

  final List<RunSample> samples;
  final List<int> segmentStarts;

  /// Wall-clock seconds spent paused before each of [segmentStarts] (running
  /// totals, same length), so moving time can be turned back into clock
  /// time (GPX export). Zeros when unknown.
  final List<int> pausedBefore;

  /// Indices of route points that start a new stretch after a pause (see
  /// `RouteRecorder.breaks`): the map doesn't join them, GPX starts a new
  /// segment there. Kept here so the route column keeps its 1.0 format.
  final List<int> routeBreaks;

  RunSamples(
    List<RunSample> samples, {
    List<int> segmentStarts = const [],
    List<int>? pausedBefore,
    List<int> routeBreaks = const [],
  })  : samples = List.unmodifiable(samples),
        segmentStarts = List.unmodifiable(segmentStarts),
        pausedBefore = List.unmodifiable(
            pausedBefore != null && pausedBefore.length == segmentStarts.length
                ? pausedBefore
                : List.filled(segmentStarts.length, 0)),
        routeBreaks = List.unmodifiable(routeBreaks);

  RunSamples withRouteBreaks(List<int> breaks) =>
      RunSamples(samples, segmentStarts: segmentStarts, pausedBefore: pausedBefore, routeBreaks: breaks);

  /// Wall-clock seconds paused before moving second [t].
  int pausedBeforeTime(num t) {
    var paused = 0;
    for (var k = 0; k < segmentStarts.length; k++) {
      if (samples[segmentStarts[k]].t <= t) paused = pausedBefore[k];
    }
    return paused;
  }

  bool get isEmpty => samples.isEmpty;
  int get length => samples.length;

  /// Compact JSON: one array per field rather than one object per sample,
  /// with whole numbers written without a decimal point.
  /// `{"v":1,"t":[…],"d":[…],"c":[…],"a":[…],"s":[…],"g":[…],"p":[…],"r":[…]}`.
  /// `a` holds null where a sample had no altitude. Optional keys are left
  /// out when empty: `a` (no altitude), `s` (no steps), `g`/`p` (no
  /// pauses), `r` (no route breaks).
  String encode() {
    final hasAltitude = samples.any((s) => s.alt != null);
    final hasSteps = samples.any((s) => s.steps != 0);
    return jsonEncode({
      'v': 1,
      't': [for (final s in samples) s.t],
      'd': [for (final s in samples) _round(s.d, 10)],
      'c': [for (final s in samples) _round(s.kcal, 100)],
      if (hasAltitude) 'a': [for (final s in samples) s.alt == null ? null : _round(s.alt!, 10)],
      if (hasSteps) 's': [for (final s in samples) s.steps],
      if (segmentStarts.isNotEmpty) 'g': segmentStarts,
      if (pausedBefore.any((p) => p != 0)) 'p': pausedBefore,
      if (routeBreaks.isNotEmpty) 'r': routeBreaks,
    });
  }

  /// Null if [json] isn't a readable sample string: bad samples only cost
  /// the breakdown, never the run.
  static RunSamples? decode(Object? json) {
    if (json is! String || json.isEmpty) return null;
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      final t = m['t'] as List, d = m['d'] as List, c = m['c'] as List;
      final a = m['a'] as List?;
      final n = t.length;
      final s = (m['s'] as List?) ?? List.filled(n, 0);
      if (d.length != n || c.length != n || s.length != n || (a != null && a.length != n)) {
        return null;
      }
      final samples = [
        for (var i = 0; i < n; i++)
          RunSample(
            t: (t[i] as num).toInt(),
            d: (d[i] as num).toDouble(),
            kcal: (c[i] as num).toDouble(),
            alt: (a?[i] as num?)?.toDouble(),
            steps: (s[i] as num).toInt(),
          ),
      ];
      final rawStarts = [for (final g in (m['g'] as List?) ?? const []) (g as num).toInt()];
      final rawPaused = [for (final p in (m['p'] as List?) ?? const []) (p as num).toInt()];
      final starts = <int>[], paused = <int>[];
      for (var k = 0; k < rawStarts.length; k++) {
        if (rawStarts[k] <= 0 || rawStarts[k] >= n) continue;
        starts.add(rawStarts[k]);
        paused.add(rawPaused.length == rawStarts.length ? rawPaused[k] : 0);
      }
      return RunSamples(
        samples,
        segmentStarts: starts,
        pausedBefore: paused,
        routeBreaks: [for (final r in (m['r'] as List?) ?? const []) (r as num).toInt()],
      );
    } catch (_) {
      return null;
    }
  }

  /// Keeps every [step]-th sample, plus the last one and both sides of every
  /// pause, so totals and segment boundaries survive. For fitting long runs
  /// into a cloud document.
  RunSamples thinned(int step) {
    if (step <= 1 || samples.length < 3) return this;
    final starts = segmentStarts.toSet();
    final kept = <RunSample>[];
    final newStarts = <int>[];
    for (var i = 0; i < samples.length; i++) {
      final keep = i % step == 0 ||
          i == samples.length - 1 ||
          starts.contains(i) ||
          starts.contains(i + 1);
      if (!keep) continue;
      if (starts.contains(i)) newStarts.add(kept.length);
      kept.add(samples[i]);
    }
    return RunSamples(kept, segmentStarts: newStarts, pausedBefore: pausedBefore, routeBreaks: routeBreaks);
  }

  /// Metres climbed, from altitude smoothed over a few samples with a
  /// [elevationHysteresisMeters] dead band. Starts afresh after each pause;
  /// a stretch with fewer than [elevationSmoothingSamples] altitudes adds
  /// nothing. Null if no sample has an altitude.
  double? get elevationGain {
    final starts = segmentStarts.toSet();
    final window = <double>[];
    double? reference;
    var gain = 0.0;
    var any = false;
    for (var i = 0; i < samples.length; i++) {
      if (starts.contains(i)) {
        window.clear();
        reference = null;
      }
      final alt = samples[i].alt;
      if (alt == null || !alt.isFinite) continue;
      any = true;
      window.add(alt);
      if (window.length > elevationSmoothingSamples) window.removeAt(0);
      // A full window before the first reference, so one noisy reading
      // can't anchor the dead band.
      if (window.length < elevationSmoothingSamples) continue;
      final smoothed = window.reduce((a, b) => a + b) / window.length;
      if (reference == null) {
        reference = smoothed;
      } else if (smoothed - reference >= elevationHysteresisMeters) {
        gain += smoothed - reference;
        reference = smoothed;
      } else if (reference - smoothed >= elevationHysteresisMeters) {
        reference = smoothed;
      }
    }
    return any ? gain : null;
  }

  /// Rounds to 1/[per] and writes whole values as ints ("1200", not "1200.0").
  static num _round(double v, int per) {
    if (!v.isFinite) return 0;
    final r = (v * per).round() / per;
    return r == r.truncateToDouble() ? r.toInt() : r;
  }
}

/// Collects [RunSample]s while a run is tracked. Pure; the tracking notifier
/// decides when to sample.
class SampleRecorder {
  final List<RunSample> _samples;
  final List<int> _segmentStarts;
  final List<int> _pausedBefore;
  bool _gap = false;
  int _pendingPaused = 0;

  SampleRecorder() : _samples = [], _segmentStarts = [], _pausedBefore = [];

  /// Continues from a checkpoint; the next sample starts a new segment,
  /// since the run was interrupted.
  SampleRecorder.from(RunSamples previous)
      : _samples = [...previous.samples],
        _segmentStarts = [...previous.segmentStarts],
        _pausedBefore = [...previous.pausedBefore] {
    markGap(pausedSeconds: _pausedBefore.isEmpty ? 0 : _pausedBefore.last);
  }

  int get length => _samples.length;

  /// Call on resume: the next sample begins a new segment. [pausedSeconds]
  /// is the wall-clock time paused so far in the run (a running total).
  void markGap({int pausedSeconds = 0}) {
    if (_samples.isEmpty) return;
    _gap = true;
    _pendingPaused = pausedSeconds;
  }

  /// A sample at the same time as the last one replaces it (e.g. a pause or
  /// finish landing on a timer tick); one from earlier is ignored.
  void record(RunSample sample) {
    if (_samples.isNotEmpty) {
      final last = _samples.last;
      if (sample.t < last.t) return;
      if (sample.t == last.t) {
        _samples[_samples.length - 1] = sample;
        return;
      }
    }
    if (_gap) {
      _segmentStarts.add(_samples.length);
      _pausedBefore.add(_pendingPaused);
      _gap = false;
    }
    _samples.add(sample);
  }

  RunSamples get snapshot => RunSamples(_samples, segmentStarts: _segmentStarts, pausedBefore: _pausedBefore);
}
