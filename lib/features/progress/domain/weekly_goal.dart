import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/rewards/domain/streaks.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

/// Weekly distance goals. Weeks run Monday to Sunday in local time, the
/// same weeks the home screen's weekly totals use.
abstract final class WeeklyGoal {
  /// Goal choices, in the user's unit (km or mi).
  static const presets = [5, 10, 15, 20, 30];

  /// A custom goal, in the user's unit.
  static const double minCustom = 1;
  static const double maxCustom = 1000;

  /// Moop reacts as the week's distance crosses these shares of the goal.
  static const halfway = 0.5;

  /// [value] in km or mi as metres.
  static double toMeters(double value, {required bool isKm}) => value * (isKm ? 1000 : kmPerMile * 1000);

  /// [meters] in km or mi.
  static double fromMeters(double meters, {required bool isKm}) => meters / (isKm ? 1000 : kmPerMile * 1000);

  /// Goals snap to multiples of this (in the new unit) when the user
  /// switches between km and mi.
  static const int unitSwitchStep = 5;

  /// [meters] re-expressed as a round goal in the other unit: the nearest
  /// multiple of [unitSwitchStep] there, at least one step. A 10 km goal
  /// becomes 5 mi; a 10 mi goal, 15 km.
  static double snapToUnit(double meters, {required bool isKm}) {
    final value = fromMeters(meters, isKm: isKm);
    final steps = (value / unitSwitchStep).round().clamp(1, (maxCustom / unitSwitchStep).floor());
    return toMeters((steps * unitSwitchStep).toDouble(), isKm: isKm);
  }

  /// The preset matching [meters] in the user's unit, if any.
  static int? presetFor(double meters, {required bool isKm}) {
    final value = fromMeters(meters, isKm: isKm);
    for (final p in presets) {
      if ((value - p).abs() < 0.001) return p;
    }
    return null;
  }
}

/// Monday 00:00 (local) of the week containing [t]. Stepped by calendar
/// days, never by 24 hours, so daylight saving can't shift it.
DateTime weekStartOf(DateTime t) {
  final day = localDay(t);
  return addDays(day, -(day.weekday - DateTime.monday));
}

/// Distance run in the week starting [monday].
double weekDistance(Iterable<ActivityModel> runs, DateTime monday) {
  final next = addDays(monday, 7);
  return runs
      .where((r) => !r.startTime.isBefore(monday) && r.startTime.isBefore(next))
      .fold<double>(0, (sum, r) => sum + r.distanceMeters);
}

/// How the current week is going against the goal.
class GoalProgress {
  final double goalMeters;
  final double doneMeters;

  const GoalProgress({required this.goalMeters, required this.doneMeters});

  /// 0 – 1; capped, so a doubled goal still draws a full ring.
  double get fraction => goalMeters <= 0 ? 0 : (doneMeters / goalMeters).clamp(0.0, 1.0);

  /// Uncapped, for "150%".
  int get percent => goalMeters <= 0 ? 0 : (doneMeters / goalMeters * 100).floor();

  bool get hit => goalMeters > 0 && doneMeters >= goalMeters;

  /// 0 below halfway, 1 from halfway, 2 once the goal is hit.
  int get milestone => hit ? 2 : (fraction >= WeeklyGoal.halfway ? 1 : 0);
}

GoalProgress goalProgress(Iterable<ActivityModel> runs, double goalMeters, DateTime now) =>
    GoalProgress(goalMeters: goalMeters, doneMeters: weekDistance(runs, weekStartOf(now)));

/// Weeks in a row the goal was hit, ending with this week if it's already
/// hit, else with last week (this week can still count). Measured against
/// the current goal: past goals aren't kept.
int goalStreak(Iterable<ActivityModel> runs, double goalMeters, DateTime now) {
  if (goalMeters <= 0) return 0;
  final totals = <DateTime, double>{};
  for (final r in runs) {
    final monday = weekStartOf(r.startTime);
    totals[monday] = (totals[monday] ?? 0) + r.distanceMeters;
  }
  bool hit(DateTime monday) => (totals[monday] ?? 0) >= goalMeters;

  var week = weekStartOf(now);
  if (!hit(week)) week = addDays(week, -7);
  var streak = 0;
  while (hit(week)) {
    streak++;
    week = addDays(week, -7);
  }
  return streak;
}

/// The Moop reaction due on the home screen: the milestone reached this
/// week, if it's higher than the one already celebrated for this week and
/// goal ([seen], as stored by [milestoneKey]). Null if nothing's due.
int? milestoneToCelebrate(GoalProgress progress, DateTime now, String? seen) {
  final m = progress.milestone;
  if (m == 0) return null;
  final key = milestoneKey(now, progress.goalMeters);
  final parts = seen?.split('|');
  final seenLevel = parts != null && parts.length == 2 && parts[0] == key ? int.tryParse(parts[1]) ?? 0 : 0;
  return m > seenLevel ? m : null;
}

/// Identifies a week and goal, so changing the goal mid-week can celebrate
/// again against the new one.
String milestoneKey(DateTime now, double goalMeters) =>
    '${weekStartOf(now).millisecondsSinceEpoch}:${goalMeters.round()}';

/// What to store once [milestone] is celebrated.
String seenMilestone(DateTime now, double goalMeters, int milestone) =>
    '${milestoneKey(now, goalMeters)}|$milestone';
