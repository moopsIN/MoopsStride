import 'dart:convert';

import 'package:stride/features/tracking/models/run_samples.dart';

/// Distances a run's best stretch is measured over (metres): 1K, 5K, 10K
/// and the half marathon.
const List<double> bestEffortDistances = [1000, 5000, 10000, 21097.5];

/// The quickest any stretch of [samples] covered [meters], in seconds of
/// moving time, or null if the run didn't go that far. The start of the
/// stretch is interpolated between samples, so it isn't tied to the 5 s
/// grid. Plausibility (GPS glitches, bike rides) is judged by records.
double? bestEffortSeconds(RunSamples samples, double meters) {
  final s = samples.samples;
  if (s.length < 2 || s.last.d - s.first.d < meters) return null;
  double? best;
  var i = 0;
  for (var j = 1; j < s.length; j++) {
    final target = s[j].d - meters;
    if (target < s.first.d) continue;
    while (i + 1 < j && s[i + 1].d <= target) {
      i++;
    }
    // s[i].d <= target, and the stretch starts somewhere in sample i → i+1.
    final a = s[i], b = s[i + 1];
    final startT = b.d > a.d ? a.t + (target - a.d) / (b.d - a.d) * (b.t - a.t) : a.t.toDouble();
    final seconds = s[j].t - startT;
    if (seconds > 0 && (best == null || seconds < best)) best = seconds;
  }
  return best;
}

/// A run's best times over [bestEffortDistances], from its samples. Worked
/// out once (at save, import or pull) and kept in the local database, so
/// records never need to read samples.
class BestEfforts {
  /// Distance in metres → seconds.
  final Map<double, double> seconds;
  const BestEfforts(this.seconds);

  factory BestEfforts.fromSamples(RunSamples samples) => BestEfforts({
        for (final m in bestEffortDistances) m: ?bestEffortSeconds(samples, m),
      });

  /// `{"1000":312.4,"5000":1620}`, one decimal.
  String encode() => jsonEncode({
        for (final e in seconds.entries) e.key.toString(): (e.value * 10).round() / 10,
      });

  /// Null for missing or unreadable input.
  static BestEfforts? decode(Object? json) {
    if (json is! String || json.isEmpty) return null;
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return BestEfforts({
        for (final e in m.entries) ?double.tryParse(e.key): (e.value as num).toDouble(),
      });
    } catch (_) {
      return null;
    }
  }
}
