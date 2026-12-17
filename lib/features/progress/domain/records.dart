import 'package:stride/features/rewards/domain/streaks.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/run_samples.dart';

/// Personal records, in display order.
enum RecordId {
  fastest1k(1000),
  fastest5k(5000),
  fastest10k(10000),
  fastestHalf(21097.5),
  longestRun,
  longestStreak,
  biggestWeek;

  /// For the fastest-distance records: the distance in metres.
  final double? meters;
  const RecordId([this.meters]);

  bool get isFastest => meters != null;

  static const fastest = [fastest1k, fastest5k, fastest10k, fastestHalf];

  /// Records worth a celebration when a saved run beats them. Streak and
  /// weekly distance creep up run by run, so they'd celebrate constantly.
  static const celebrated = [fastest1k, fastest5k, fastest10k, fastestHalf, longestRun];
}

/// Faster than this over a record distance is a GPS glitch, not a runner.
const double maxPlausibleEffortKmH = 30;

/// The quickest any stretch of [samples] covered [meters], in seconds of
/// moving time, or null if the run didn't go that far. The start of the
/// stretch is interpolated between samples, so it isn't tied to the 5 s grid.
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
  if (best == null || meters / best * 3.6 > maxPlausibleEffortKmH) return null;
  return best;
}

/// A run's best times over each record distance, from its samples.
class BestEfforts {
  final Map<RecordId, double> seconds;
  const BestEfforts(this.seconds);

  static const none = BestEfforts({});

  factory BestEfforts.fromSamples(RunSamples samples) => BestEfforts({
        for (final id in RecordId.fastest) id: ?bestEffortSeconds(samples, id.meters!),
      });
}

/// One record: seconds for the fastest-distance records, metres for the
/// longest run and biggest week, days for the streak.
class RecordEntry {
  final RecordId id;
  final double value;

  /// When it was set: the run's start, the last day of the streak, or the
  /// Monday of the week.
  final DateTime date;

  /// The run that set it (null for the streak and the week).
  final String? activityId;

  /// The record this one beat, when it's reported as newly set.
  final RecordEntry? previous;

  const RecordEntry({required this.id, required this.value, required this.date, this.activityId, this.previous});

  RecordEntry beating(RecordEntry previous) =>
      RecordEntry(id: id, value: value, date: date, activityId: activityId, previous: previous);
}

class Records {
  final Map<RecordId, RecordEntry> entries;
  const Records(this.entries);

  static const empty = Records({});

  RecordEntry? operator [](RecordId id) => entries[id];
  bool get isEmpty => entries.isEmpty;

  /// Records over [runs]. Runs with samples (from 1.2) count their best
  /// stretch from [efforts]; older runs count whole runs at least that long
  /// by average pace. On a tie the earlier record stands.
  static Records compute(Iterable<ActivityModel> runs, Map<String, BestEfforts> efforts) {
    final sorted = runs.toList()..sort((a, b) => a.startTime.compareTo(b.startTime));
    final out = <RecordId, RecordEntry>{};

    void offer(RecordId id, double value, DateTime date, String? activityId, {required bool lowerWins}) {
      final current = out[id];
      if (current == null || (lowerWins ? value < current.value : value > current.value)) {
        out[id] = RecordEntry(id: id, value: value, date: date, activityId: activityId);
      }
    }

    for (final run in sorted) {
      final own = efforts[run.id];
      for (final id in RecordId.fastest) {
        final meters = id.meters!;
        double? seconds = own?.seconds[id];
        if (seconds == null && run.distanceMeters >= meters && run.durationSeconds > 0) {
          seconds = run.durationSeconds * meters / run.distanceMeters;
        }
        if (seconds != null) offer(id, seconds, run.startTime, run.id, lowerWins: true);
      }
      if (run.distanceMeters > 0) {
        offer(RecordId.longestRun, run.distanceMeters, run.startTime, run.id, lowerWins: false);
      }
    }

    final streak = _longestStreak(sorted.map((r) => r.startTime));
    if (streak != null) offer(RecordId.longestStreak, streak.$1.toDouble(), streak.$2, null, lowerWins: false);

    final week = _biggestWeek(sorted);
    if (week != null) offer(RecordId.biggestWeek, week.$1, week.$2, null, lowerWins: false);

    return Records(out);
  }

  /// Length and last day of the longest run of consecutive days; the
  /// earliest on a tie.
  static (int, DateTime)? _longestStreak(Iterable<DateTime> starts) {
    final days = starts.map(localDay).toSet().toList()..sort();
    if (days.isEmpty) return null;
    var best = (1, days.first);
    var length = 1;
    for (var i = 1; i < days.length; i++) {
      length = addDays(days[i - 1], 1) == days[i] ? length + 1 : 1;
      if (length > best.$1) best = (length, days[i]);
    }
    return best;
  }

  /// Distance and Monday of the week (Monday to Sunday, local time) with the
  /// most distance; the earliest on a tie.
  static (double, DateTime)? _biggestWeek(List<ActivityModel> sorted) {
    final weeks = <DateTime, double>{};
    for (final run in sorted) {
      final day = localDay(run.startTime);
      final monday = addDays(day, -(day.weekday - DateTime.monday));
      weeks[monday] = (weeks[monday] ?? 0) + run.distanceMeters;
    }
    (double, DateTime)? best;
    for (final monday in weeks.keys.toList()..sort()) {
      final meters = weeks[monday]!;
      if (meters > 0 && (best == null || meters > best.$1)) best = (meters, monday);
    }
    return best;
  }
}

/// Records [runId] set by beating an earlier record, each with the record
/// it beat. A first-ever record (nothing to beat) isn't celebrated.
List<RecordEntry> newRecords({required Records before, required Records after, required String runId}) => [
      for (final id in RecordId.celebrated)
        if ((after[id], before[id]) case (final entry?, final old?) when entry.activityId == runId)
          entry.beating(old),
    ];
