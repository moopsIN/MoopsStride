import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/features/progress/domain/recap.dart';
import 'package:stride/features/progress/providers/recap_provider.dart';
import 'package:stride/features/rewards/domain/badges.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

import '../../helpers/synthetic_runs.dart';

ActivityModel run(DateTime start, double km, {int seconds = 1800}) =>
    oldRun(id: 'r${start.toIso8601String()}', start: start, meters: km * 1000, seconds: seconds);

/// One run in October, then a busy November 2026.
final busyNovember = [
  run(DateTime(2026, 10, 12, 7), 1, seconds: 420),
  run(DateTime(2026, 11, 2, 7), 5, seconds: 1800), // Monday
  run(DateTime(2026, 11, 3, 7, 30), 3, seconds: 1100),
  run(DateTime(2026, 11, 4, 18), 10.5, seconds: 3900),
  run(DateTime(2026, 11, 7, 8), 6, seconds: 2200), // Saturday
  run(DateTime(2026, 11, 14, 9), 4, seconds: 1500), // Saturday
  run(DateTime(2026, 11, 21, 22), 2, seconds: 800), // Saturday night
];

void main() {
  group('aggregation', () {
    final november = RecapPeriod.month(2026, 11);

    test('an empty or single-run month has no recap', () {
      expect(Recap.of(november, const []), isNull);
      expect(Recap.of(november, [run(DateTime(2026, 11, 5, 7), 5)]), isNull);
      expect(Recap.of(november, busyNovember.take(2)), isNull, reason: 'only one of them is in November');
    });

    test('a busy month', () {
      final r = Recap.of(november, busyNovember)!;
      expect(r.runs, 6);
      expect(r.distanceMeters, 30500);
      expect(r.seconds, 1800 + 1100 + 3900 + 2200 + 1500 + 800);
      expect(r.longestRunMeters, 10500);
      expect(r.bestStreakDays, 3);
      expect(r.favouriteWeekday, DateTime.saturday);
      expect(r.favouriteDayPart, DayPart.morning);
      // First stride came in October, so it isn't November's.
      expect(r.badges, [BadgeId.run5k, BadgeId.run10k, BadgeId.total10, BadgeId.streak3, BadgeId.nightOwl]);
      expect(r.levelBefore, 1);
      expect(r.levelAfter, 4);
      expect(r.levelsGained, 3);
    });

    test('favourites break ties by distance, then by the earlier one', () {
      final r = Recap.of(RecapPeriod.month(2026, 11), [
        run(DateTime(2026, 11, 2, 7), 3), // Monday morning
        run(DateTime(2026, 11, 3, 19), 8), // Tuesday evening
      ])!;
      expect(r.favouriteWeekday, DateTime.tuesday);
      expect(r.favouriteDayPart, DayPart.evening);

      final even = Recap.of(RecapPeriod.month(2026, 11), [
        run(DateTime(2026, 11, 2, 7), 5),
        run(DateTime(2026, 11, 3, 7), 5),
      ])!;
      expect(even.favouriteWeekday, DateTime.monday);
    });

    test('parts of the day', () {
      expect(DayPart.of(DateTime(2026, 1, 1, 4, 59)), DayPart.night);
      expect(DayPart.of(DateTime(2026, 1, 1, 5)), DayPart.morning);
      expect(DayPart.of(DateTime(2026, 1, 1, 12)), DayPart.afternoon);
      expect(DayPart.of(DateTime(2026, 1, 1, 17)), DayPart.evening);
      expect(DayPart.of(DateTime(2026, 1, 1, 21)), DayPart.night);
    });

    test('year boundaries: New Year\'s Eve belongs to the old year', () {
      final runs = [
        run(DateTime(2026, 12, 30, 9), 5),
        run(DateTime(2026, 12, 31, 23, 30), 4),
        run(DateTime(2027, 1, 1, 0, 10), 3),
      ];
      expect(Recap.of(RecapPeriod.year(2026), runs)!.distanceMeters, 9000);
      expect(Recap.of(RecapPeriod.month(2026, 12), runs)!.runs, 2);
      expect(Recap.of(RecapPeriod.year(2027), runs), isNull);
    });

    test('a year recap sums its months', () {
      final r = Recap.of(RecapPeriod.year(2026), busyNovember)!;
      expect(r.runs, 7);
      expect(r.badges.first, BadgeId.firstStride);
      expect(r.levelBefore, 1);
    });

    test('period keys and January rolls back to December', () {
      expect(RecapPeriod.month(2026, 11).key, '2026-11');
      expect(RecapPeriod.month(2027, 0).key, '2026-12');
      expect(RecapPeriod.year(2026).key, '2026');
      expect(RecapPeriod.year(2026, preview: true).key, '2026-preview');
    });
  });

  group('which recap the home screen offers', () {
    final runs = [
      ...busyNovember,
      run(DateTime(2026, 12, 2, 7), 5),
      run(DateTime(2026, 12, 9, 7), 6),
      run(DateTime(2027, 1, 4, 7), 4), // only one in January
    ];
    String? shown(DateTime now, [Set<String> dismissed = const {}]) =>
        Recap.toShow(now, runs, dismissed)?.period.key;

    test('last month during the first week of a month', () {
      expect(shown(DateTime(2026, 12, 1, 8)), '2026-11');
      expect(shown(DateTime(2026, 12, 7, 22)), '2026-11');
      expect(shown(DateTime(2026, 12, 8, 8)), isNull);
    });

    test('the year from 20 December to the end of January, before the month', () {
      expect(shown(DateTime(2026, 12, 19)), isNull);
      expect(shown(DateTime(2026, 12, 20)), '2026-preview');
      expect(shown(DateTime(2027, 1, 3)), '2026');
      expect(shown(DateTime(2027, 1, 31, 23)), '2026');
      expect(shown(DateTime(2027, 2, 1)), isNull, reason: 'January had a single run');
    });

    test('dismissing the December preview still shows the final year in January', () {
      expect(shown(DateTime(2026, 12, 21), {'2026-preview'}), isNull);
      expect(shown(DateTime(2027, 1, 3), {'2026-preview'}), '2026');
    });

    test('dismissed ones make way for the next, then nothing', () {
      expect(shown(DateTime(2027, 1, 3), {'2026'}), '2026-12');
      expect(shown(DateTime(2027, 1, 3), {'2026', '2026-12'}), isNull);
      expect(shown(DateTime(2026, 12, 3), {'2026-11'}), isNull);
    });
  });

  group('dismissals', () {
    test('are remembered on the device', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      ProviderContainer make() => ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);

      final c = make();
      c.read(recapDismissalsProvider.notifier).dismiss(RecapPeriod.month(2026, 11));
      expect(c.read(recapDismissalsProvider), {'2026-11'});
      c.dispose();

      final again = make();
      addTearDown(again.dispose);
      expect(again.read(recapDismissalsProvider), {'2026-11'});
    });
  });
}
