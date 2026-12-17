import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/progress/presentation/progress_screen.dart';
import 'package:stride/features/progress/presentation/weekly_goal_sheet.dart';
import 'package:stride/features/progress/domain/recap.dart';
import 'package:stride/features/progress/presentation/recap_screen.dart';
import 'package:stride/features/progress/providers/recap_provider.dart';
import 'package:stride/features/tracking/presentation/run_breakdown_view.dart';
import 'package:stride/features/tracking/presentation/run_summary_screen.dart';
import 'package:stride/features/onboarding/presentation/onboarding_screen.dart';
import 'package:stride/features/rewards/presentation/badges_screen.dart';
import 'package:stride/features/tracking/presentation/tracking_screen.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';
import 'package:stride/l10n/l10n.dart';

import '../helpers/harness.dart';
import '../helpers/synthetic_runs.dart';

/// One run per length band of the breakdown.
final breakdownRuns = {
  // Under 5 minutes: the one-line verdict.
  '0.8 km': syntheticRun([leg(290, 10)], id: 'short'),
  // Per-minute bars, walk and fast zones.
  '2.5 km': syntheticRun([leg(300, 5), leg(600, 12)], id: 'mid'),
  // Per-km bars with the speed line, four zones, a pause and some hills.
  '10 km': syntheticRun(
    [leg(1200, 9), leg(600, 12.5), leg(1700, 10), leg(300, 6)],
    id: 'long',
    pausesAt: [1800],
    altitude: (t) => 520 + 25 * math.sin(t / 600),
  ),
};

/// A full year, busiest in November: every recap section has content.
final recapRuns = [
  for (var month = 1; month <= 12; month++)
    for (var i = 0; i < (month == 11 ? 9 : 3); i++)
      oldRun(
        id: 'y$month-$i',
        start: DateTime(2026, month, 2 + i * 2, i.isEven ? 7 : 21, 30),
        meters: 3000.0 + i * 1500 + month * 300,
        seconds: 1200 + i * 500,
      ),
];

/// Deeper checks per language than screens_test: every onboarding step,
/// the badges screen, and a narrow phone for the busiest screens.
void main() {
  setUpAll(setUpScreenTests);

  for (final locale in supportedAppLocales) {
    final tag = locale.toLanguageTag();

    testWidgets('every onboarding step renders ($tag)', (tester) async {
      await pumpScreen(tester, const OnboardingScreen(), locale: locale, size: const Size(360, 740));
      await settleFrames(tester);
      final pager = tester.widget<PageView>(find.byType(PageView)).controller!;
      var steps = 0;
      for (var page = 0; page < 20; page++) {
        pager.jumpToPage(page);
        await settleFrames(tester, frames: 5);
        expect(tester.takeException(), isNull, reason: 'step $page');
        if (pager.page!.round() != page) break; // past the last step
        steps++;
      }
      expect(steps, greaterThanOrEqualTo(8));
      await disposeScreen(tester);
    });

    testWidgets('badges screen ($tag)', (tester) async {
      await pumpScreen(tester, const BadgesScreen(), locale: locale, size: const Size(360, 740));
      await settleFrames(tester);
      expect(tester.takeException(), isNull);
      await disposeScreen(tester);
    });

    for (final MapEntry(key: name, value: run) in breakdownRuns.entries) {
      for (final speedMode in SpeedDisplay.values) {
        testWidgets('summary breakdown, $name, ${speedMode.name}, 320 px ($tag)', (tester) async {
          await pumpScreen(
            tester,
            RunSummaryScreen(activity: run),
            locale: locale,
            size: const Size(320, 640),
            prefs: {'speedDisplay': speedMode.name},
          );
          await settleFrames(tester);
          expect(find.byType(RunBreakdownView), findsOneWidget);
          await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -1500));
          await settleFrames(tester, frames: 5);
          await screenshot(tester, 'breakdown_${run.id}_${speedMode.name}_$tag');
          expect(tester.takeException(), isNull);
          await disposeScreen(tester);
        });
      }
    }

    testWidgets('progress with every record, 320 px ($tag)', (tester) async {
      await tester.runAsync(() async {
        final db = LocalDatabase.instance;
        await (await db.database).delete('activities');
        for (final (i, day) in [1, 2, 3, 4, 8].indexed) {
          await db.insertActivity(syntheticRun(
            [leg(2700 + i * 600, 9 + i * 0.4)],
            id: 'r$i',
            start: DateTime(2026, 12, day, 7),
          ).toMap());
        }
        await db.insertActivity(oldRun(id: 'half', start: DateTime(2026, 11, 2, 7), meters: 21300, seconds: 7480).toMap());
      });
      await pumpScreen(tester, const ProgressScreen(), locale: locale, size: const Size(320, 640));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await settleFrames(tester);
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await settleFrames(tester, frames: 5);
      await screenshot(tester, 'progress_records_$tag');
      expect(tester.takeException(), isNull);
      await disposeScreen(tester);
    });

    for (final (name, goal) in [('no goal', null), ('goal under way', 10000.0), ('goal hit', 5000.0)]) {
      testWidgets('home with $name, 320 px ($tag)', (tester) async {
        await tester.runAsync(() async {
          final db = LocalDatabase.instance;
          await (await db.database).delete('activities');
          await (await db.database).delete('user_profile');
          await db.updateUserProfile({'goal': 'Fun', 'weekly_goal_m': goal});
          // 6.2 km so far this week.
          await db.insertActivity(oldRun(id: 'w', start: DateTime.now(), meters: 6200, seconds: 2300).toMap());
        });
        await pumpScreen(
          tester,
          const TrackingScreen(),
          locale: locale,
          size: const Size(320, 640),
          tracking: TrackingState(currentLocation: const LatLng(22.72, 75.86)),
        );
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
        await settleFrames(tester);
        await screenshot(tester, 'home_${name.replaceAll(' ', '_')}_$tag');
        expect(tester.takeException(), isNull);

        // The weekly tile opens the goal picker.
        await tester.tap(find.byIcon(goal == 5000.0 ? Icons.emoji_events_rounded : Icons.calendar_today_rounded));
        await settleFrames(tester, frames: 10);
        expect(find.byType(WeeklyGoalSheet), findsOneWidget);
        await screenshot(tester, 'goal_sheet_${name.replaceAll(' ', '_')}_$tag');
        expect(tester.takeException(), isNull);
        await disposeScreen(tester);
      });
    }

    for (final period in [RecapPeriod.month(2026, 11), RecapPeriod.year(2026)]) {
      testWidgets('recap ${period.key}, 320 px ($tag)', (tester) async {
        await pumpScreen(
          tester,
          RecapScreen(recap: Recap.of(period, recapRuns)!),
          locale: locale,
          size: const Size(320, 640),
        );
        await settleFrames(tester);
        await screenshot(tester, 'recap_${period.key}_$tag');
        await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -1200));
        await settleFrames(tester, frames: 5);
        expect(tester.takeException(), isNull);
        await disposeScreen(tester);
      });
    }

    testWidgets('home offers the month\'s recap and it opens, 320 px ($tag)', (tester) async {
      await tester.runAsync(() async {
        final db = LocalDatabase.instance;
        await (await db.database).delete('activities');
        for (final r in recapRuns) {
          await db.insertActivity(r.toMap());
        }
      });
      await pumpScreen(
        tester,
        const TrackingScreen(),
        locale: locale,
        size: const Size(320, 640),
        tracking: TrackingState(currentLocation: const LatLng(22.72, 75.86)),
        overrides: [recapClockProvider.overrideWithValue(() => DateTime(2026, 12, 2, 9))],
      );
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await settleFrames(tester);
      expect(find.byType(RecapBanner), findsOneWidget);
      await screenshot(tester, 'home_recap_$tag');
      expect(tester.takeException(), isNull);

      await tester.tap(find.byType(RecapBanner));
      await settleFrames(tester, frames: 10);
      expect(find.byType(RecapScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeScreen(tester);
    });

    testWidgets('auto-paused run fits a small 320 px phone ($tag)', (tester) async {
      await pumpScreen(
        tester,
        const TrackingScreen(),
        locale: locale,
        size: const Size(320, 640),
        tracking: TrackingState(
          status: TrackingStatus.paused,
          autoPaused: true,
          currentLocation: const LatLng(22.72, 75.86),
          distanceMeters: 4210,
          durationSeconds: 1537,
          currentSteps: 5012,
        ),
      );
      await settleFrames(tester);
      await screenshot(tester, 'auto_paused_$tag');
      expect(find.byIcon(Icons.pause_rounded), findsWidgets);
      expect(tester.takeException(), isNull);
      await disposeScreen(tester);
    });

    testWidgets('live run fits a small 320 px phone ($tag)', (tester) async {
      await pumpScreen(
        tester,
        const TrackingScreen(),
        locale: locale,
        size: const Size(320, 640),
        tracking: TrackingState(
          status: TrackingStatus.paused,
          currentLocation: const LatLng(22.72, 75.86),
          distanceMeters: 42195,
          durationSeconds: 4 * 3600 + 59 * 60 + 59,
          speedKmH: 8.5,
          currentSteps: 58210,
        ),
      );
      await settleFrames(tester);
      expect(tester.takeException(), isNull);
      await disposeScreen(tester);
    });
  }
}
