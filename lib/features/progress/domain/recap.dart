import 'package:stride/features/rewards/domain/badges.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/features/rewards/domain/streaks.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

enum RecapKind { month, year }

/// A calendar month or year, in local time. [end] is exclusive.
class RecapPeriod {
  final RecapKind kind;
  final DateTime start;
  final DateTime end;

  /// The year's card shown in late December, before the year is over. It's
  /// dismissed separately from the final one shown in January.
  final bool preview;

  const RecapPeriod._(this.kind, this.start, this.end, {this.preview = false});

  factory RecapPeriod.month(int year, int month) =>
      RecapPeriod._(RecapKind.month, DateTime(year, month), DateTime(year, month + 1));

  factory RecapPeriod.year(int year, {bool preview = false}) =>
      RecapPeriod._(RecapKind.year, DateTime(year), DateTime(year + 1), preview: preview);

  int get year => start.year;
  int get month => start.month;

  /// Remembers a dismissal: "2026-11", "2026-preview" or "2026".
  String get key => kind == RecapKind.year
      ? (preview ? '$year-preview' : '$year')
      : '$year-${month.toString().padLeft(2, '0')}';

  bool contains(DateTime t) => !t.isBefore(start) && t.isBefore(end);

  @override
  bool operator ==(Object other) =>
      other is RecapPeriod && other.kind == kind && other.start == start && other.preview == preview;

  @override
  int get hashCode => Object.hash(kind, start, preview);

  @override
  String toString() => 'RecapPeriod($key)';
}

/// When the runs started, in four broad parts of the day.
enum DayPart {
  /// 5:00 – 11:59
  morning,

  /// 12:00 – 16:59
  afternoon,

  /// 17:00 – 20:59
  evening,

  /// 21:00 – 4:59
  night;

  static DayPart of(DateTime t) => switch (t.hour) {
        >= 5 && < 12 => DayPart.morning,
        >= 12 && < 17 => DayPart.afternoon,
        >= 17 && < 21 => DayPart.evening,
        _ => DayPart.night,
      };
}

/// A month or year of running, for the shareable recap card.
class Recap {
  /// A recap needs at least this many runs in the period.
  static const int minRuns = 2;

  /// The monthly card shows for this many days into the next month.
  static const int monthWindowDays = 7;

  /// The yearly card shows from this day of December to the end of January.
  static const int yearFromDecemberDay = 20;

  final RecapPeriod period;
  final int runs;
  final double distanceMeters;
  final int seconds;
  final double longestRunMeters;

  /// Longest run of consecutive days inside the period.
  final int bestStreakDays;

  /// Badges first earned during the period, in catalogue order.
  final List<BadgeId> badges;

  /// Level before the period and at its end (or now, for a period still
  /// running), for Moop before and after.
  final int levelBefore;
  final int levelAfter;

  /// The weekday (DateTime.monday … sunday) and part of the day with the
  /// most runs; ties go to the one with more distance, then the earlier.
  final int favouriteWeekday;
  final DayPart favouriteDayPart;

  const Recap({
    required this.period,
    required this.runs,
    required this.distanceMeters,
    required this.seconds,
    required this.longestRunMeters,
    required this.bestStreakDays,
    required this.badges,
    required this.levelBefore,
    required this.levelAfter,
    required this.favouriteWeekday,
    required this.favouriteDayPart,
  });

  int get levelsGained => levelAfter - levelBefore;

  /// Null with fewer than [minRuns] runs in [period].
  static Recap? of(RecapPeriod period, Iterable<ActivityModel> allRuns) {
    final all = {for (final r in allRuns) r.id: r}.values.toList();
    final inPeriod = all.where((r) => period.contains(r.startTime)).toList()
      ..sort((a, b) => a.startTime.compareTo(b.startTime));
    if (inPeriod.length < minRuns) return null;

    final before = RewardsEngine.compute(all.where((r) => r.startTime.isBefore(period.start)), period.start);
    final atEnd = RewardsEngine.compute(all.where((r) => r.startTime.isBefore(period.end)), period.end);

    return Recap(
      period: period,
      runs: inPeriod.length,
      distanceMeters: inPeriod.fold(0, (s, r) => s + r.distanceMeters),
      seconds: inPeriod.fold(0, (s, r) => s + r.durationSeconds),
      longestRunMeters: inPeriod.fold(0, (m, r) => r.distanceMeters > m ? r.distanceMeters : m),
      bestStreakDays: longestStreak(inPeriod.map((r) => r.startTime)),
      badges: [
        for (final id in BadgeId.values)
          if (atEnd.earned[id] case final e? when period.contains(e.earnedAt) && !before.earned.containsKey(id)) id,
      ],
      levelBefore: before.level,
      levelAfter: atEnd.level,
      favouriteWeekday: _favourite(inPeriod, (r) => r.startTime.weekday, [for (var d = 1; d <= 7; d++) d]),
      favouriteDayPart: _favourite(inPeriod, (r) => DayPart.of(r.startTime), DayPart.values),
    );
  }

  /// The key with the most runs, then the most distance, then the first in
  /// [order].
  static T _favourite<T>(List<ActivityModel> runs, T Function(ActivityModel) keyOf, List<T> order) {
    final count = <T, int>{};
    final meters = <T, double>{};
    for (final r in runs) {
      final k = keyOf(r);
      count[k] = (count[k] ?? 0) + 1;
      meters[k] = (meters[k] ?? 0) + r.distanceMeters;
    }
    var best = order.firstWhere(count.containsKey);
    for (final k in order) {
      final c = count[k] ?? 0, bc = count[best] ?? 0;
      if (c > bc || (c == bc && (meters[k] ?? 0) > (meters[best] ?? 0))) best = k;
    }
    return best;
  }

  /// The recap the home screen should offer at [now], if any: the year's
  /// from 20 December to the end of January, else last month's during the
  /// first week of a month. Skips periods with too few runs and ones the
  /// user dismissed ([dismissed] holds [RecapPeriod.key]s).
  static Recap? toShow(DateTime now, Iterable<ActivityModel> runs, Set<String> dismissed) {
    final candidates = <RecapPeriod>[
      if (now.month == 12 && now.day >= yearFromDecemberDay) RecapPeriod.year(now.year, preview: true),
      if (now.month == 1) RecapPeriod.year(now.year - 1),
      if (now.day <= monthWindowDays) RecapPeriod.month(now.year, now.month - 1),
    ];
    for (final period in candidates) {
      if (dismissed.contains(period.key)) continue;
      final recap = Recap.of(period, runs);
      if (recap != null) return recap;
    }
    return null;
  }
}
