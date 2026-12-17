import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/review/review_prompt.dart';

import '../../helpers/synthetic_runs.dart';

void main() {
  final installed = DateTime(2026, 12, 1, 9);

  bool ask({
    ReviewMoment moment = ReviewMoment.runSaved,
    DateTime? now,
    DateTime? firstSeen,
    DateTime? lastAsked,
    int savedRuns = 3,
    bool runKept = true,
    bool inRun = false,
  }) =>
      ReviewPolicy.shouldAsk(
        moment: moment,
        now: now ?? DateTime(2026, 12, 10, 9),
        firstSeen: firstSeen ?? installed,
        lastAsked: lastAsked,
        savedRuns: savedRuns,
        runKept: runKept,
        inRun: inRun,
      );

  group('policy', () {
    test('after the 3rd saved run or later', () {
      expect(ask(savedRuns: 2), isFalse);
      expect(ask(savedRuns: 3), isTrue);
      expect(ask(savedRuns: 40), isTrue);
    });

    test('after a celebration, from the second run', () {
      expect(ask(moment: ReviewMoment.celebrationClosed, savedRuns: 1), isFalse);
      expect(ask(moment: ReviewMoment.celebrationClosed, savedRuns: 2), isTrue);
    });

    test('never in the first 2 days after install', () {
      expect(ask(now: installed.add(const Duration(days: 1, hours: 23))), isFalse);
      expect(ask(now: installed.add(const Duration(days: 2))), isTrue);
      expect(ask(moment: ReviewMoment.celebrationClosed, now: installed.add(const Duration(hours: 5))), isFalse);
    });

    test('never without a known install time', () {
      expect(
        ReviewPolicy.shouldAsk(
          moment: ReviewMoment.runSaved,
          now: DateTime(2026, 12, 10),
          firstSeen: null,
          lastAsked: null,
          savedRuns: 10,
          runKept: true,
          inRun: false,
        ),
        isFalse,
      );
    });

    test('never after a discarded or too-short run, or mid-run', () {
      expect(ask(runKept: false), isFalse);
      expect(ask(moment: ReviewMoment.celebrationClosed, runKept: false), isFalse);
      expect(ask(inRun: true), isFalse);
    });

    test('at most once every 90 days', () {
      final now = DateTime(2026, 12, 10, 9);
      expect(ask(now: now, lastAsked: now.subtract(const Duration(days: 89))), isFalse);
      expect(ask(now: now, lastAsked: now.subtract(const Duration(days: 90))), isTrue);
    });
  });

  group('prompter', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDatabase.pathOverride = inMemoryDatabasePath;
    });

    setUp(() async {
      await (await LocalDatabase.instance.database).delete('activities');
      for (var i = 0; i < 3; i++) {
        await LocalDatabase.instance.insertActivity(
            oldRun(id: 'r$i', start: DateTime(2026, 12, 2 + i, 7), meters: 3000, seconds: 1100).toMap());
      }
    });

    test('remembers the first launch only once, asks, then holds off for 90 days', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var requests = 0;
      final prompter = ReviewPrompter(prefs, request: () async {
        requests++;
        return true;
      });
      await prompter.markFirstSeen(installed);
      await prompter.markFirstSeen(installed.add(const Duration(days: 30))); // later launches don't move it

      final day10 = DateTime(2026, 12, 10, 9);
      expect(await prompter.maybeAsk(ReviewMoment.runSaved, runKept: true, now: day10), isTrue);
      expect(await prompter.maybeAsk(ReviewMoment.celebrationClosed, runKept: true, now: day10), isFalse);
      expect(await prompter.maybeAsk(ReviewMoment.runSaved, runKept: true, now: day10.add(const Duration(days: 91))),
          isTrue);
      expect(requests, 2);
    });

    test('too early after install: nothing is requested or recorded', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var requests = 0;
      final prompter = ReviewPrompter(prefs, request: () async {
        requests++;
        return true;
      });
      await prompter.markFirstSeen(installed);
      expect(await prompter.maybeAsk(ReviewMoment.runSaved, runKept: true, now: installed.add(const Duration(hours: 3))),
          isFalse);
      expect(requests, 0);
      expect(prefs.getInt('review_last_asked'), isNull);
    });
  });
}
