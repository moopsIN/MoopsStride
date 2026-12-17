import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/features/progress/domain/weekly_goal.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

import '../../helpers/synthetic_runs.dart';

ActivityModel km(double distanceKm, DateTime start, [String? id]) =>
    oldRun(id: id ?? 'r${start.millisecondsSinceEpoch}', start: start, meters: distanceKm * 1000, seconds: 600);

void main() {
  group('weeks', () {
    test('start on Monday at local midnight', () {
      expect(weekStartOf(DateTime(2026, 12, 17, 19)), DateTime(2026, 12, 14)); // Thursday
      expect(weekStartOf(DateTime(2026, 12, 14)), DateTime(2026, 12, 14)); // Monday 00:00
      expect(weekStartOf(DateTime(2026, 12, 20, 23, 59)), DateTime(2026, 12, 14)); // Sunday night
      expect(weekStartOf(DateTime(2026, 12, 21, 0, 0, 1)), DateTime(2026, 12, 21));
    });

    test('daylight saving changes do not shift the week', () {
      // Clocks change on Sunday 29 March 2026 in Europe, 8 March in the US.
      for (final t in [
        DateTime(2026, 3, 29, 23, 30),
        DateTime(2026, 3, 31, 7),
        DateTime(2026, 3, 8, 12),
        DateTime(2026, 3, 10, 7),
        DateTime(2026, 10, 25, 22),
      ]) {
        final monday = weekStartOf(t);
        expect(monday.weekday, DateTime.monday, reason: '$t');
        expect((monday.hour, monday.minute), (0, 0), reason: '$t');
        expect(t.isBefore(monday), isFalse);
      }
    });

    test('a run late on Sunday counts for that week, one just after midnight for the next', () {
      final runs = [km(5, DateTime(2026, 12, 20, 23, 59)), km(3, DateTime(2026, 12, 21, 0, 1))];
      expect(weekDistance(runs, DateTime(2026, 12, 14)), 5000);
      expect(weekDistance(runs, DateTime(2026, 12, 21)), 3000);
    });
  });

  group('units', () {
    test('goals are metres; presets read in the unit they were set in', () {
      expect(WeeklyGoal.toMeters(10, isKm: true), 10000);
      expect(WeeklyGoal.toMeters(10, isKm: false), closeTo(16093.44, 0.001));
      expect(WeeklyGoal.fromMeters(16093.44, isKm: false), closeTo(10, 1e-9));
      expect(WeeklyGoal.presetFor(10000, isKm: true), 10);
      expect(WeeklyGoal.presetFor(16093.44, isKm: false), 10);
      // A 10 km goal is about 6.2 mi: shown as a custom value after switching.
      expect(WeeklyGoal.presetFor(10000, isKm: false), isNull);
      expect(WeeklyGoal.fromMeters(10000, isKm: false), closeTo(6.21, 0.01));
    });

    test('switching units rounds the goal to a whole 5 in the new unit', () {
      double toMiles(double meters) => WeeklyGoal.fromMeters(WeeklyGoal.snapToUnit(meters, isKm: false), isKm: false);
      double toKm(double meters) => WeeklyGoal.fromMeters(WeeklyGoal.snapToUnit(meters, isKm: true), isKm: true);
      expect(toMiles(10000), closeTo(5, 1e-9)); // 6.2 mi
      expect(toMiles(20000), closeTo(10, 1e-9)); // 12.4 mi
      expect(toMiles(30000), closeTo(20, 1e-9)); // 18.6 mi
      expect(toMiles(5000), closeTo(5, 1e-9), reason: 'never below 5'); // 3.1 mi
      expect(toKm(WeeklyGoal.toMeters(10, isKm: false)), closeTo(15, 1e-9)); // 16.1 km
      expect(toKm(WeeklyGoal.toMeters(5, isKm: false)), closeTo(10, 1e-9)); // 8.0 km
      expect(WeeklyGoal.presetFor(WeeklyGoal.snapToUnit(10000, isKm: false), isKm: false), 5);
    });

    test('the settings switch rounds a preset goal, and leaves custom or no goal alone', () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDatabase.pathOverride = inMemoryDatabasePath;
      final db = LocalDatabase.instance;
      await (await db.database).delete('user_profile');
      await db.updateUserProfile({'units_preference': 'km', 'weekly_goal_m': 10000.0});
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
        syncEngineProvider.overrideWithValue(SyncEngine(auth: MockFirebaseAuth(), firestore: FakeFirebaseFirestore())),
      ]);
      addTearDown(c.dispose);

      await c.read(isKmProvider.notifier).setKm(false);
      var row = (await db.getUserProfile())!;
      expect(row['units_preference'], 'mi');
      expect(row['weekly_goal_m'] as double, closeTo(WeeklyGoal.toMeters(5, isKm: false), 1e-6));
      expect((await c.read(profileProvider.future)).weeklyGoalMeters, closeTo(8046.72, 1e-6));

      await c.read(isKmProvider.notifier).setKm(false); // no change, no rounding
      await c.read(isKmProvider.notifier).setKm(true);
      row = (await db.getUserProfile())!;
      expect(row['weekly_goal_m'], 10000.0); // 5 mi = 8.0 km → 10 km

      await db.updateUserProfile({'weekly_goal_m': null});
      await c.read(isKmProvider.notifier).setKm(false);
      expect((await db.getUserProfile())!['weekly_goal_m'], isNull);

      // A custom goal stays exact (12 km reads as 7.5 mi, not 5 or 10).
      await c.read(isKmProvider.notifier).setKm(true);
      await db.updateUserProfile({'weekly_goal_m': 12000.0});
      await c.read(isKmProvider.notifier).setKm(false);
      expect((await db.getUserProfile())!['weekly_goal_m'], 12000.0);
    });
  });

  group('progress', () {
    final now = DateTime(2026, 12, 17, 19); // Thursday
    final thisWeek = [km(3, DateTime(2026, 12, 14, 7)), km(3, DateTime(2026, 12, 16, 7))];
    final lastWeek = [km(12, DateTime(2026, 12, 9, 7))];

    test('counts this week only, capped for the ring but not the percentage', () {
      final p = goalProgress([...thisWeek, ...lastWeek], 10000, now);
      expect(p.doneMeters, 6000);
      expect(p.fraction, 0.6);
      expect(p.percent, 60);
      expect(p.hit, isFalse);
      expect(p.milestone, 1);

      final over = goalProgress([...thisWeek, km(9, DateTime(2026, 12, 17, 7))], 10000, now);
      expect(over.fraction, 1);
      expect(over.percent, 150);
      expect(over.milestone, 2);
    });

    test('changing the goal mid-week re-reads the same runs', () {
      expect(goalProgress(thisWeek, 10000, now).milestone, 1);
      expect(goalProgress(thisWeek, 5000, now).hit, isTrue);
      expect(goalProgress(thisWeek, 20000, now).milestone, 0);
    });
  });

  group('Moop milestones', () {
    final now = DateTime(2026, 12, 17, 19);
    GoalProgress at(double done, [double goal = 10000]) => GoalProgress(goalMeters: goal, doneMeters: done);

    test('each milestone once per week', () {
      expect(milestoneToCelebrate(at(4000), now, null), isNull);
      expect(milestoneToCelebrate(at(5000), now, null), 1);
      final seenHalf = seenMilestone(now, 10000, 1);
      expect(milestoneToCelebrate(at(6000), now, seenHalf), isNull);
      expect(milestoneToCelebrate(at(10000), now, seenHalf), 2);
      final seenHit = seenMilestone(now, 10000, 2);
      expect(milestoneToCelebrate(at(12000), now, seenHit), isNull);
    });

    test('a new week starts over', () {
      final seen = seenMilestone(now, 10000, 2);
      expect(milestoneToCelebrate(at(5000), DateTime(2026, 12, 22), seen), 1);
    });

    test('a new goal mid-week can be celebrated again', () {
      final seen = seenMilestone(now, 10000, 2);
      expect(milestoneToCelebrate(at(10000, 15000), now, seen), 1);
    });

    test('garbage in the stored value is treated as nothing seen', () {
      expect(milestoneToCelebrate(at(5000), now, 'nonsense'), 1);
    });
  });

  group('goal streak', () {
    final now = DateTime(2026, 12, 17, 19); // week of 14 Dec
    List<ActivityModel> weeks(List<double> kmPerWeekOldestFirst) => [
          for (final (i, d) in kmPerWeekOldestFirst.indexed)
            if (d > 0) km(d, DateTime(2026, 12, 15 - 7 * (kmPerWeekOldestFirst.length - 1 - i), 7)),
        ];

    test('this week counts once hit; until then it runs to last week', () {
      expect(goalStreak(weeks([10, 12, 11, 3]), 10000, now), 3);
      expect(goalStreak(weeks([10, 12, 11, 10]), 10000, now), 4);
    });

    test('a missed week breaks it', () {
      expect(goalStreak(weeks([10, 4, 11, 3]), 10000, now), 1);
      expect(goalStreak(weeks([10, 12, 4, 3]), 10000, now), 0);
    });

    test('no goal, no streak', () {
      expect(goalStreak(weeks([10, 10]), 0, now), 0);
    });
  });

  group('profile', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDatabase.pathOverride = inMemoryDatabasePath;
    });

    setUp(() async => (await LocalDatabase.instance.database).delete('user_profile'));

    test('the goal is saved in metres, marked for sync, and can be removed', () async {
      await LocalDatabase.instance.updateUserProfile({'goal': 'Fun', 'synced': 1});
      final c = ProviderContainer(overrides: [
        syncEngineProvider.overrideWithValue(SyncEngine(auth: MockFirebaseAuth(), firestore: FakeFirebaseFirestore())),
      ]);
      addTearDown(c.dispose);
      await c.read(profileProvider.future);

      expect(await c.read(profileProvider.notifier).setWeeklyGoal(16093.44), isTrue);
      expect(c.read(profileProvider).value!.weeklyGoalMeters, 16093.44);
      var row = (await LocalDatabase.instance.getUserProfile())!;
      expect(row['weekly_goal_m'], 16093.44);
      expect(row['synced'], 0, reason: 'goes to the cloud with the profile');
      expect(row['goal'], 'Fun', reason: 'other fields untouched');

      await c.read(profileProvider.notifier).setWeeklyGoal(null);
      expect(c.read(profileProvider).value!.weeklyGoalMeters, isNull);
      row = (await LocalDatabase.instance.getUserProfile())!;
      expect(row['weekly_goal_m'], isNull);
    });

    test('a goal loaded from the profile row', () async {
      await LocalDatabase.instance.updateUserProfile({'weekly_goal_m': 20000.0});
      final c = ProviderContainer(overrides: [
        syncEngineProvider.overrideWithValue(SyncEngine(auth: MockFirebaseAuth(), firestore: FakeFirebaseFirestore())),
      ]);
      addTearDown(c.dispose);
      expect((await c.read(profileProvider.future)).weeklyGoalMeters, 20000);
    });
  });
}
