// Stages the real app in store-worthy states on a device, one language at a
// time, and prints a marker when each frame is ready. tool/store_screenshots.py
// watches for the markers and captures the device screen with adb, so the
// images are true device frames (status bar, real map tiles).
//
// Nothing here touches a real account: auth and Firestore are mocks, and the
// runs, route and profile are made up.
import 'dart:async';
import 'dart:math' as math;

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart' hide Split;
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/auth/providers/auth_provider.dart';
import 'package:stride/features/onboarding/presentation/onboarding_screen.dart';
import 'package:stride/features/onboarding/providers/onboarding_provider.dart';
import 'package:stride/features/splash/splash_screen.dart';
import 'package:stride/features/progress/presentation/progress_screen.dart';
import 'package:stride/features/rewards/domain/unlocks.dart';
import 'package:stride/features/rewards/presentation/badges_screen.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';
import 'package:stride/features/tracking/models/split.dart';
import 'package:stride/features/tracking/presentation/run_summary_screen.dart';
import 'package:stride/features/tracking/presentation/tracking_screen.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';

/// Store listing language → where its sample run happens.
class Shoot {
  final String folder; // Play Console language code
  final Locale locale;
  final LatLng park;
  const Shoot(this.folder, this.locale, this.park);
}

const shoots = [
  Shoot('en-US', Locale('en'), LatLng(51.5073, -0.1657)), // Hyde Park, London
  Shoot(
    'es-419',
    Locale('es'),
    LatLng(19.4204, -99.1819),
  ), // Bosque de Chapultepec, CDMX
  Shoot(
    'pt-BR',
    Locale('pt', 'BR'),
    LatLng(-23.5874, -46.6576),
  ), // Parque Ibirapuera, São Paulo
  Shoot('de-DE', Locale('de'), LatLng(52.5145, 13.3501)), // Tiergarten, Berlin
];

class FakeAuth extends AuthNotifier {
  @override
  User? build() => MockUser(uid: 'demo', email: 'alex@example.com');
}

/// Never answers "does this account have cloud data?", so the splash screen
/// waits on its final frame instead of moving on.
class HoldingSyncEngine extends SyncEngine {
  HoldingSyncEngine()
    : super(auth: MockFirebaseAuth(), firestore: FakeFirebaseFirestore());
  @override
  Future<CloudDataStatus> checkCloudData(String uid) =>
      Completer<CloudDataStatus>().future;
}

/// Onboarding with a goal already picked, so the step shows a selection.
class PickedGoal extends OnboardingNotifier {
  @override
  OnboardingState build() => OnboardingState(goal: 'Endurance');
}

class StagedTracking extends TrackingNotifier {
  final TrackingState staged;
  StagedTracking(this.staged);
  @override
  TrackingState build() => staged;
}

/// A smooth, slightly irregular loop around [center], like a park run.
/// Wobble comes from a few fixed sines, so every run of this tool draws the
/// same route.
List<LatLng> parkLoop(
  LatLng center, {
  double radiusMeters = 780,
  int points = 420,
}) {
  final metersPerDegLat = 111195.0;
  final metersPerDegLng = 111195.0 * math.cos(center.latitude * math.pi / 180);
  return [
    for (var i = 0; i <= points; i++)
      () {
        final t = i / points * 2 * math.pi;
        final r =
            radiusMeters *
            (1 +
                0.16 * math.sin(2 * t + 0.7) +
                0.08 * math.sin(5 * t + 1.9) +
                0.03 * math.sin(11 * t));
        // Slightly oval, wider east-west.
        return LatLng(
          center.latitude + r * 0.72 * math.sin(t) / metersPerDegLat,
          center.longitude + r * math.cos(t) / metersPerDegLng,
        );
      }(),
  ];
}

double routeMeters(List<LatLng> route) {
  var total = 0.0;
  for (var i = 1; i < route.length; i++) {
    total += haversineMeters(route[i - 1], route[i]);
  }
  return total;
}

/// Splits for [meters] at a gently varying ~5'20"/km.
List<Split> splitsFor(double meters, int seconds) {
  final full = meters ~/ 1000;
  final perKm = seconds / (meters / 1000);
  final wobble = [6, -4, -9, 3, -7, 10, -2];
  final out = <Split>[
    for (var k = 0; k < full; k++)
      Split(1000, (perKm + wobble[k % wobble.length]).round()),
  ];
  final used = out.fold<int>(0, (s, x) => s + x.durationSeconds);
  final rest = meters - full * 1000;
  if (rest >= 50) out.add(Split(rest, seconds - used));
  return out;
}

Future<void> seedProfile() async {
  await (await LocalDatabase.instance.database).delete('user_profile');
  await LocalDatabase.instance.updateUserProfile({
    'goal': 'Endurance',
    'experience_level': 'Intermediate',
    'gender': 'Female',
    'age': 31,
    'height': 168.0,
    'weight': 60.0,
    'activity_level': 'Active',
    'units_preference': 'km',
  });
}

/// Without a profile the app is "new": splash and onboarding behave as on
/// a first launch.
Future<void> clearProfile() async =>
    (await LocalDatabase.instance.database).delete('user_profile');

/// Three weeks of believable history ending today, with a 5-day streak,
/// a 10K and plenty of badges and XP.
Future<void> seedHistory() async {
  final db = await LocalDatabase.instance.database;
  await db.delete('activities');
  final now = DateTime.now();
  // (days ago, km, minutes, hour)
  const plan = [
    (21, 4.1, 24, 7),
    (19, 5.0, 28, 6),
    (17, 3.2, 19, 18),
    (15, 6.4, 36, 7),
    (14, 5.2, 29, 8),
    (12, 7.8, 44, 7),
    (10, 4.6, 26, 19),
    (8, 10.2, 58, 7),
    (7, 5.5, 31, 6),
    (5, 6.1, 33, 18),
    (4, 4.3, 24, 7),
    (3, 8.4, 46, 7),
    (2, 5.0, 27, 6),
    (1, 6.7, 37, 19),
    (0, 3.4, 19, 7),
  ];
  for (final (i, (daysAgo, km, minutes, hour)) in plan.indexed) {
    final start = DateTime(now.year, now.month, now.day - daysAgo, hour, 10);
    final meters = km * 1000, seconds = minutes * 60 + 17;
    await LocalDatabase.instance.insertActivity(
      ActivityModel(
        id: 'demo$i',
        type: 'run',
        startTime: start,
        endTime: start.add(Duration(seconds: seconds)),
        distanceMeters: meters,
        durationSeconds: seconds,
        avgPace: seconds / 60 / km,
        caloriesEstimate: km * 62,
        steps: (km * 1310).round(),
        routePoints: const [],
        splits: splitsFor(meters, seconds),
        synced: true,
      ).toMap(),
    );
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  testWidgets('store screenshots', (tester) async {
    // Full screen: no status or navigation bar, so frames show only the app
    // (and no stray notification icons).
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await seedHistory();

    for (final shoot in shoots) {
      final loop = parkLoop(shoot.park);
      final fullMeters = routeMeters(loop);
      const fullSeconds = 27 * 60 + 41;

      Future<void> show(
        String name,
        Widget screen, {
        TrackingState? tracking,
        int settleMs = 6000,
        SyncEngine? sync,
        double? mapZoom,
        bool scrollToSegmented = false,
      }) async {
        // `--only 04_live_run` (tool/store_screenshots.py) re-takes one frame.
        const only = String.fromEnvironment('STRIDE_ONLY');
        if (only.isNotEmpty && name != only) return;
        SharedPreferences.setMockInitialValues({
          'isKm': true,
          'speedDisplay': 'speed',
          'units_in_profile': true,
        });
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              authProvider.overrideWith(FakeAuth.new),
              trackingProvider.overrideWith(
                () => StagedTracking(
                  tracking ?? TrackingState(currentLocation: shoot.park),
                ),
              ),
              // Signed-out engine: sync is a no-op, so the seeded history is never
              // "corrected" against the empty fake cloud.
              syncEngineProvider.overrideWithValue(
                sync ?? SyncEngine(auth: MockFirebaseAuth(), firestore: FakeFirebaseFirestore()),
              ),
              onboardingProvider.overrideWith(PickedGoal.new),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: ThemeMode.light,
              locale: shoot.locale,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: supportedAppLocales,
              home: screen,
            ),
          ),
        );
        if (mapZoom != null) {
          // The app frames the map for a runner (street level); pull back so
          // the park and route read at a glance.
          await wait(2000);
          final map = tester.widget<FlutterMap>(find.byType(FlutterMap).first);
          final controller = map.mapController!;
          controller.move(controller.camera.center, mapZoom);
        }
        if (scrollToSegmented) {
          // Settings: bring the preferences (speed or pace) into view.
          await wait(1500);
          // It's below the fold (not built yet), so scroll until it is.
          await tester.scrollUntilVisible(
            find.byType(SegmentedButton<SpeedDisplay>),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.drag(find.byType(Scrollable).first, const Offset(0, -250));
        }
        // Map tiles come from the network; give them and the entrance
        // animations time to land.
        await wait(settleMs);
        // ignore: avoid_print
        print('STRIDE_SHOT ${shoot.folder}/$name');
        await wait(3500); // the host captures during this window
      }

      // 1. Splash, held on its final frame (first launch: no profile yet).
      await clearProfile();
      await show(
        '01_splash',
        const SplashScreen(),
        sync: HoldingSyncEngine(),
        settleMs: 4500,
      );

      // 2. Onboarding: choosing a goal.
      await show(
        '02_onboarding_goal',
        const OnboardingScreen(),
        settleMs: 2500,
      );
      await seedProfile();

      // 4. Home: ready to run, Moop on the start button.
      await show('03_home', const TrackingScreen(), mapZoom: 15.6);

      // 5. Mid-run: 3 km in, route behind, live speed.
      final partial = loop.sublist(0, (loop.length * 0.65).round());
      await show(
        '04_live_run',
        const TrackingScreen(),
        mapZoom: 15.2,
        tracking: TrackingState(
          status: TrackingStatus.active,
          routePoints: partial,
          currentLocation: partial.last,
          distanceMeters: routeMeters(partial),
          durationSeconds: 1095,
          startTime: DateTime.now().subtract(const Duration(seconds: 1095)),
          speedKmH: 11.3,
          currentSteps: 4380,
          caloriesEstimate: 212,
        ),
      );

      final run = ActivityModel(
        id: 'hero-${shoot.folder}',
        type: 'run',
        startTime: DateTime.now().subtract(const Duration(minutes: 40)),
        endTime: DateTime.now().subtract(const Duration(minutes: 12)),
        distanceMeters: fullMeters,
        durationSeconds: fullSeconds,
        avgPace: fullSeconds / 60 / (fullMeters / 1000),
        caloriesEstimate: 341,
        steps: 6104,
        routePoints: loop,
        splits: splitsFor(fullMeters, fullSeconds),
      );

      // 6. The finished run as a shareable card.
      await show('05_run_summary', RunSummaryScreen(activity: run));

      // 7. Celebration: a level-up straight after the run.
      await show(
        '06_celebration',
        RunSummaryScreen(activity: run, unlocks: const Unlocks(newLevel: 9)),
        settleMs: 7000,
      );

      // 8. Progress: totals, streak, records, chart and history.
      await show('07_progress', const ProgressScreen());

      // 9. Badges.
      await show('08_badges', const BadgesScreen());
    }

    await tester.pumpWidget(const SizedBox());
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // ignore: avoid_print
    print('STRIDE_SHOTS_DONE');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
