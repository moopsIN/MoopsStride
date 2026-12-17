import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/onboarding/presentation/onboarding_screen.dart';
import 'package:stride/features/rewards/presentation/badges_screen.dart';
import 'package:stride/features/tracking/presentation/tracking_screen.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';
import 'package:stride/l10n/l10n.dart';

import '../helpers/harness.dart';

/// Deeper checks per language than screens_test: every onboarding step,
/// the badges screen, and a narrow phone for the busiest screen.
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
