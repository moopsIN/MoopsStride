import 'package:stride/features/rewards/domain/streaks.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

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

/// Faster than this over a record's distance isn't a runner: a GPS
/// glitch or a bike ride. Set just above the world records (about 27, 24,
/// 23 and 22 km/h), and applied to whole-run averages too.
const Map<RecordId, double> maxPlausibleKmH = {
  RecordId.fastest1k: 27,
  RecordId.fastest5k: 24,
  RecordId.fastest10k: 23,
  RecordId.fastestHalf: 22,
};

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
  /// stretch ([ActivityModel.bestEfforts]); others count whole runs at least
  /// that long by average pace. Anything faster than [maxPlausibleKmH] is
  /// ignored. On a tie the earlier record stands.
  static Records compute(Iterable<ActivityModel> runs) {
    final sorted = runs.toList()..sort((a, b) => a.startTime.compareTo(b.startTime));
    final out = <RecordId, RecordEntry>{};

    void offer(RecordId id, double value, DateTime date, String? activityId, {required bool lowerWins}) {
      final current = out[id];
      if (current == null || (lowerWins ? value < current.value : value > current.value)) {
        out[id] = RecordEntry(id: id, value: value, date: date, activityId: activityId);
      }
    }

    bool plausible(RecordId id, double seconds) =>
        seconds > 0 && id.meters! / seconds * 3.6 <= maxPlausibleKmH[id]!;

    for (final run in sorted) {
      final own = run.bestEfforts;
      for (final id in RecordId.fastest) {
        final meters = id.meters!;
        double? seconds = own?.seconds[meters];
        if (seconds != null && !plausible(id, seconds)) seconds = null;
        if (seconds == null && run.distanceMeters >= meters && run.durationSeconds > 0) {
          seconds = run.durationSeconds * meters / run.distanceMeters;
          if (!plausible(id, seconds)) seconds = null;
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
