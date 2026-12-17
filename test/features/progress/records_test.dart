import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/progress/data/best_efforts_store.dart';
import 'package:stride/features/progress/domain/records.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

import '../../helpers/synthetic_runs.dart';

Map<String, BestEfforts> effortsOf(Iterable<ActivityModel> runs) => {
      for (final r in runs)
        if (r.samples != null) r.id: BestEfforts.fromSamples(r.samples!),
    };

Records recordsOf(List<ActivityModel> runs) => Records.compute(runs, effortsOf(runs));

void main() {
  group('best stretch inside a run', () {
    // 3 km at 10 km/h, then 3 km at 12 km/h.
    final negativeSplit = syntheticRun([leg(1080, 10), leg(900, 12)]);

    test('finds the fastest window, not the whole-run average', () {
      final s = negativeSplit.samples!;
      expect(bestEffortSeconds(s, 1000), closeTo(300, 1)); // 1 km at 12 km/h
      // The last 3 km at 12 km/h plus 2 km at 10 km/h before them.
      expect(bestEffortSeconds(s, 5000), closeTo(900 + 720, 2));
      expect(bestEffortSeconds(s, 10000), isNull, reason: 'the run was only 6 km');
    });

    test('a stretch can start between samples', () {
      // 1 km covered at 10 km/h exactly: 360 s, wherever it starts.
      final steady = syntheticRun([leg(900, 10)]).samples!;
      expect(bestEffortSeconds(steady, 1000), closeTo(360, 0.5));
    });

    test('a GPS glitch faster than any runner is ignored', () {
      final glitch = syntheticRun([leg(600, 10), leg(90, 45), leg(600, 10)]).samples!;
      expect(bestEffortSeconds(glitch, 1000), isNull);
    });

    test('BestEfforts holds every distance the run covered', () {
      final efforts = BestEfforts.fromSamples(negativeSplit.samples!);
      expect(efforts.seconds.keys, [RecordId.fastest1k, RecordId.fastest5k]);
    });
  });

  group('records', () {
    final oct1 = DateTime(2026, 10, 1, 7);
    final nov1 = DateTime(2026, 11, 1, 7);

    test('runs with samples count their best stretch; older runs their average', () {
      final old = oldRun(id: 'old', start: oct1, meters: 5200, seconds: 1800);
      final fresh = syntheticRun([leg(1080, 10), leg(900, 12)], id: 'new', start: nov1);
      final r = recordsOf([fresh, old]);
      expect(r[RecordId.fastest5k]!.activityId, 'new');
      expect(r[RecordId.fastest5k]!.value, closeTo(1620, 2));
      expect(r[RecordId.fastest5k]!.date, nov1);
      expect(r[RecordId.fastest1k]!.activityId, 'new');
      expect(r[RecordId.fastest10k], isNull);
      expect(r[RecordId.longestRun]!.activityId, 'new');
    });

    test('an older run scales its whole-run time to the distance', () {
      final r = recordsOf([oldRun(id: 'old', start: oct1, meters: 5200, seconds: 1820)]);
      expect(r[RecordId.fastest5k]!.value, closeTo(1750, 0.01));
      expect(r[RecordId.fastest1k]!.value, closeTo(350, 0.01));
      expect(r[RecordId.fastest10k], isNull);
    });

    test('a run whose best efforts are missing falls back to its average', () {
      final fresh = syntheticRun([leg(1900, 10)], id: 'new', start: nov1); // 5.28 km
      final r = Records.compute([fresh], const {});
      expect(r[RecordId.fastest5k]!.value, closeTo(1800, 1));
    });

    test('on a tie the earlier record stands', () {
      final r = recordsOf([
        oldRun(id: 'later', start: DateTime(2026, 10, 5), meters: 5000, seconds: 1500),
        oldRun(id: 'first', start: oct1, meters: 5000, seconds: 1500),
      ]);
      expect(r[RecordId.fastest5k]!.activityId, 'first');
      expect(r[RecordId.longestRun]!.activityId, 'first');
    });

    test('longest streak ends on its last day; the earliest wins a tie', () {
      Records streakOf(List<DateTime> days) =>
          recordsOf([for (final (i, d) in days.indexed) oldRun(id: 's$i', start: d, meters: 2000, seconds: 700)]);

      final r = streakOf([
        DateTime(2026, 12, 1, 7), DateTime(2026, 12, 2, 18), DateTime(2026, 12, 3, 6),
        DateTime(2026, 12, 10, 7), DateTime(2026, 12, 11, 7),
      ]);
      expect(r[RecordId.longestStreak]!.value, 3);
      expect(r[RecordId.longestStreak]!.date, DateTime(2026, 12, 3));

      final tie = streakOf([DateTime(2026, 12, 1), DateTime(2026, 12, 2), DateTime(2026, 12, 5), DateTime(2026, 12, 6)]);
      expect(tie[RecordId.longestStreak]!.date, DateTime(2026, 12, 2));
    });

    test('a streak runs through a daylight-saving change', () {
      final r = recordsOf([
        for (final (i, day) in [28, 29, 30].indexed)
          oldRun(id: 'd$i', start: DateTime(2026, 3, day, 23, 30), meters: 2000, seconds: 700),
      ]);
      expect(r[RecordId.longestStreak]!.value, 3);
    });

    test('most in a week counts Monday to Sunday', () {
      final r = recordsOf([
        oldRun(id: 'sun', start: DateTime(2026, 12, 6, 9), meters: 5000, seconds: 1800), // Sunday
        oldRun(id: 'mon', start: DateTime(2026, 12, 7, 9), meters: 3000, seconds: 1100),
        oldRun(id: 'tue', start: DateTime(2026, 12, 8, 9), meters: 3000, seconds: 1100),
      ]);
      final week = r[RecordId.biggestWeek]!;
      expect(week.value, 6000);
      expect(week.date, DateTime(2026, 12, 7));
      expect(week.activityId, isNull);
    });

    test('no runs, no records', () {
      expect(Records.compute(const [], const {}).isEmpty, isTrue);
    });
  });

  group('new records', () {
    final old = oldRun(id: 'old', start: DateTime(2026, 10, 1), meters: 5200, seconds: 1800);
    final fresh = syntheticRun([leg(1080, 10), leg(900, 12)], id: 'new', start: DateTime(2026, 11, 1));

    test('are the celebrated records the run beat, each with the one it beat', () {
      final found = newRecords(before: recordsOf([old]), after: recordsOf([old, fresh]), runId: 'new');
      expect(found.map((e) => e.id), [RecordId.fastest1k, RecordId.fastest5k, RecordId.longestRun]);
      final fiveK = found.firstWhere((e) => e.id == RecordId.fastest5k);
      expect(fiveK.previous!.activityId, 'old');
      expect(fiveK.previous!.value, closeTo(1730.8, 0.1));
    });

    test('a first-ever record has nothing to beat and is not celebrated', () {
      expect(newRecords(before: Records.empty, after: recordsOf([fresh]), runId: 'new'), isEmpty);
    });

    test('equalling a record is not beating it', () {
      final twin = oldRun(id: 'twin', start: DateTime(2026, 10, 2), meters: 5200, seconds: 1800);
      expect(newRecords(before: recordsOf([old]), after: recordsOf([old, twin]), runId: 'twin'), isEmpty);
    });

    test('streak and weekly distance are never celebrated', () {
      expect(RecordId.celebrated, isNot(contains(RecordId.longestStreak)));
      expect(RecordId.celebrated, isNot(contains(RecordId.biggestWeek)));
    });
  });

  group('best efforts store', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDatabase.pathOverride = inMemoryDatabasePath;
    });

    setUp(() async => (await LocalDatabase.instance.database).delete('activities'));

    test('reads samples once, skips short and deleted runs, and follows deletes', () async {
      final db = LocalDatabase.instance;
      await db.insertActivity(syntheticRun([leg(1980, 11)], id: 'long').toMap());
      await db.insertActivity(syntheticRun([leg(200, 10)], id: 'short').toMap()); // 555 m
      await db.insertActivity(oldRun(id: 'old', start: DateTime(2026, 10, 1), meters: 5000, seconds: 1800).toMap());

      final store = BestEffortsStore();
      final first = await store.load();
      expect(first.keys, ['long']);
      expect(first['long']!.seconds[RecordId.fastest5k], closeTo(5000 / 11 * 3.6, 1));

      await db.deleteActivity('long');
      expect(await store.load(), isEmpty);

      await db.restoreActivity('long');
      expect((await store.load()).keys, ['long']);
    });
  });
}
