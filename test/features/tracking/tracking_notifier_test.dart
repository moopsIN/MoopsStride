import 'dart:async';
import 'dart:ui' show Locale;

import 'package:fake_async/fake_async.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/tracking/data/run_checkpoint.dart';
import 'package:stride/features/tracking/data/speech_service.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/split.dart';
import 'package:stride/features/tracking/providers/native_location_service.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';

/// GPS without a device: tests push fixes and flip permission/start results.
class FakeLocationService extends NativeLocationService {
  bool permission = true;
  bool startOk = true;
  int starts = 0;
  int stops = 0;
  StreamController<LocationFix> fixes = StreamController.broadcast();

  @override
  Future<bool> requestPermission() async => permission;
  @override
  Future<bool> startService() async {
    starts++;
    return startOk;
  }

  @override
  Future<void> stopService() async => stops++;
  @override
  Stream<LocationFix> getPositionStream() => fixes.stream;
  @override
  Future<LocationFix?> getCurrentPosition() async => null;
  @override
  Future<bool> isIgnoringBatteryOptimizations() async => true;

  final notifications = <String?>[];
  final notificationTitles = <String?>[];
  final notificationRunning = <bool>[];
  final notificationElapsed = <Duration>[];
  @override
  Future<void> updateNotification(
    String? text, {
    String? title,
    Duration elapsed = Duration.zero,
    bool running = false,
  }) async {
    notifications.add(text);
    notificationTitles.add(title);
    notificationRunning.add(running);
    notificationElapsed.add(elapsed);
  }

  void clearNotifications() {
    notifications.clear();
    notificationTitles.clear();
    notificationRunning.clear();
    notificationElapsed.clear();
  }

  void fix(double northMeters, {double accuracy = 5, double lat = 0, double? lng, double? altitude}) {
    fixes.add(LocationFix(
      latitude: lat + northMeters / 111195,
      longitude: lng ?? 0,
      accuracy: accuracy,
      altitude: altitude,
      timestamp: DateTime(2026),
    ));
  }
}

/// A voice without a speaker: records what would be said.
class FakeSpeech extends SpeechService {
  /// The voice prepare() reports; null means no speech on this phone.
  String? voice = 'en';
  final spoken = <String>[];
  int released = 0;
  int prepared = 0;
  int stopped = 0;
  bool? lastHeadphonesOnly;

  @override
  Future<String?> prepare(String languageTag) async {
    prepared++;
    return voice;
  }

  @override
  Future<void> release() async => released++;
  @override
  Future<void> speak(String text, {bool headphonesOnly = false}) async {
    spoken.add(text);
    lastHeadphonesOnly = headphonesOnly;
  }

  @override
  Future<void> stop() async => stopped++;
}

class MemoryCheckpointStore extends RunCheckpointStore {
  RunCheckpoint? saved;
  int saves = 0;
  int clears = 0;

  @override
  Future<void> save(RunCheckpoint checkpoint) async {
    saved = checkpoint;
    saves++;
  }

  @override
  Future<RunCheckpoint?> load() async => saved;

  @override
  Future<void> clear() async {
    saved = null;
    clears++;
  }
}

class FixedProfile extends ProfileNotifier {
  @override
  Future<ProfileState> build() async => ProfileState(weight: 70, height: 175, age: 30, gender: 'Male', isLoading: false);
}

/// Feeds raw step-counter readings into the pedometer plugin's channel.
final _steps = StreamController<int>.broadcast();

void _mockPedometer() {
  StreamSubscription<int>? sub;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
    const EventChannel('step_count'),
    MockStreamHandler.inline(
      onListen: (args, sink) => sub = _steps.stream.listen(sink.success),
      onCancel: (args) => sub?.cancel(),
    ),
  );
}

late FakeLocationService loc;
late FakeSpeech speech;
late MemoryCheckpointStore checkpoints;
late SharedPreferences prefs;

ProviderContainer makeContainer({bool miles = false, Locale locale = const Locale('en')}) {
  final container = ProviderContainer(overrides: [
    speechServiceProvider.overrideWithValue(speech),
    appLocaleProvider.overrideWithValue(locale),
    locationServiceProvider.overrideWithValue(loc),
    runCheckpointStoreProvider.overrideWithValue(checkpoints),
    sharedPreferencesProvider.overrideWithValue(prefs),
    profileProvider.overrideWith(FixedProfile.new),
    syncEngineProvider.overrideWithValue(SyncEngine(auth: MockFirebaseAuth(), firestore: FakeFirebaseFirestore())),
  ]);
  if (miles) prefs.setBool('isKm', false);
  container.listen(trackingProvider, (_, _) {});
  container.listen(profileProvider, (_, _) {});
  return container;
}

/// Runs [body] in fake time, with `clock.now()` following it.
void inFakeTime(void Function(FakeAsync async) body) => fakeAsync((async) {
      body(async);
      async.flushMicrotasks();
    });

T settle<T>(FakeAsync async, Future<T> future) {
  late T result;
  var done = false;
  future.then((v) {
    result = v;
    done = true;
  });
  async.flushMicrotasks();
  expect(done, isTrue, reason: 'future did not complete');
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDatabase.pathOverride = inMemoryDatabasePath;
    _mockPedometer();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    loc = FakeLocationService();
    speech = FakeSpeech();
    checkpoints = MemoryCheckpointStore();
  });

  group('starting', () {
    test('starts the service, goes active and checkpoints at once', () => inFakeTime((async) {
          final c = makeContainer();
          expect(settle(async, c.read(trackingProvider.notifier).startTracking()), isTrue);
          final s = c.read(trackingProvider);
          expect(s.status, TrackingStatus.active);
          expect(s.startTime, isNotNull);
          expect(loc.starts, 1);
          expect(checkpoints.saved, isNotNull);
          c.dispose();
        }));

    test('denied permission leaves everything untouched', () => inFakeTime((async) {
          loc.permission = false;
          final c = makeContainer();
          expect(settle(async, c.read(trackingProvider.notifier).startTracking()), isFalse);
          expect(c.read(trackingProvider).status, TrackingStatus.notStarted);
          expect(loc.starts, 0);
          expect(checkpoints.saved, isNull);
          c.dispose();
        }));

    test('a service that fails to start reports failure and runs no clock', () => inFakeTime((async) {
          loc.startOk = false;
          final c = makeContainer();
          expect(settle(async, c.read(trackingProvider.notifier).startTracking()), isFalse);
          async.elapse(const Duration(seconds: 30));
          expect(c.read(trackingProvider).status, TrackingStatus.notStarted);
          expect(c.read(trackingProvider).durationSeconds, 0);
          c.dispose();
        }));
  });

  group('distance', () {
    test('accumulates accepted fixes and drops bad ones', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          loc.fix(0);
          loc.fix(50);
          loc.fix(500, accuracy: 80); // poor accuracy
          loc.fix(52); // drift below the noise floor
          loc.fixes.add(LocationFix(latitude: double.nan, longitude: 0, accuracy: 5, timestamp: DateTime(2026)));
          loc.fixes.add(LocationFix(latitude: 95, longitude: 0, accuracy: 5, timestamp: DateTime(2026)));
          loc.fixes.add(LocationFix(latitude: 0, longitude: 0, accuracy: double.nan, timestamp: DateTime(2026)));
          loc.fix(100);
          async.flushMicrotasks();
          final s = c.read(trackingProvider);
          expect(s.distanceMeters, closeTo(100, 0.5));
          expect(s.routePoints, hasLength(3));
          expect(s.distanceMeters.isFinite, isTrue);
          c.dispose();
        }));

    test('fixes while paused are ignored, and the gap is not counted after resume', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fix(0);
          loc.fix(100);
          async.flushMicrotasks();
          n.pauseTracking();
          loc.fix(300);
          async.flushMicrotasks();
          expect(c.read(trackingProvider).distanceMeters, closeTo(100, 0.5));
          expect(settle(async, n.resumeTracking()), isTrue);
          loc.fix(600); // walked 500 m while paused
          loc.fix(700);
          async.flushMicrotasks();
          expect(c.read(trackingProvider).distanceMeters, closeTo(200, 0.5));
          c.dispose();
        }));

    test('a split completes at each kilometre', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          for (var m = 0; m <= 2100; m += 50) {
            loc.fix(m.toDouble());
            async.elapse(const Duration(seconds: 15));
          }
          final run = settle(async, n.stopTracking());
          expect(run.splits.where((s) => s.distanceMeters == 1000), hasLength(2));
          expect(run.splits.last.distanceMeters, closeTo(100, 1));
          expect(run.splitUnitMeters, 1000);
          c.dispose();
        }));

    test('miles users get mile splits', () => inFakeTime((async) {
          final c = makeContainer(miles: true);
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          final run = settle(async, n.stopTracking());
          expect(run.splitUnitMeters, closeTo(1609.344, 0.001));
          c.dispose();
        }));
  });

  group('time', () {
    test('duration counts active time only', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 65));
          expect(c.read(trackingProvider).durationSeconds, 65);
          n.pauseTracking();
          async.elapse(const Duration(minutes: 10));
          expect(c.read(trackingProvider).durationSeconds, 65);
          settle(async, n.resumeTracking());
          async.elapse(const Duration(seconds: 10));
          expect(c.read(trackingProvider).durationSeconds, 75);
          c.dispose();
        }));

    test('live speed follows the last minute, not the whole run', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          var m = 0.0;
          // 3 minutes at 6 km/h (100 m/min)...
          for (var i = 0; i < 18; i++) {
            m += 100 / 6;
            loc.fix(m);
            async.elapse(const Duration(seconds: 10));
          }
          expect(c.read(trackingProvider).speedKmH, closeTo(6, 0.7));
          // ...then 2 minutes at 12 km/h.
          for (var i = 0; i < 12; i++) {
            m += 200 / 6;
            loc.fix(m);
            async.elapse(const Duration(seconds: 10));
          }
          expect(c.read(trackingProvider).speedKmH, closeTo(12, 1.2));
          expect(c.read(trackingProvider).caloriesEstimate, greaterThan(0));
          c.dispose();
        }));

    test('standing still reads 0 speed and burns no activity calories', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          loc.fix(0);
          async.elapse(const Duration(minutes: 2));
          expect(c.read(trackingProvider).speedKmH, 0);
          expect(c.read(trackingProvider).caloriesEstimate, 0);
          c.dispose();
        }));
  });

  group('steps', () {
    // Pedometer events come through a platform channel outside fake time,
    // so these run on real (but instant) async.
    Future<void> deliver() => Future<void>.delayed(const Duration(milliseconds: 20));

    test('only steps taken while active count', () async {
      final c = makeContainer();
      final n = c.read(trackingProvider.notifier);
      await deliver();
      expect(await n.startTracking(), isTrue);
      _steps.add(1000); // baseline
      _steps.add(1010);
      await deliver();
      expect(c.read(trackingProvider).currentSteps, 10);
      n.pauseTracking();
      _steps.add(1050);
      await deliver();
      expect(await n.resumeTracking(), isTrue);
      _steps.add(1060);
      await deliver();
      expect(c.read(trackingProvider).currentSteps, 20);
      await n.stopTracking();
      c.dispose();
    });

    test('a counter reset (reboot) re-baselines instead of going negative', () async {
      final c = makeContainer();
      final n = c.read(trackingProvider.notifier);
      await deliver();
      expect(await n.startTracking(), isTrue);
      _steps.add(5000);
      _steps.add(5010);
      _steps.add(3); // counter restarted
      _steps.add(13);
      await deliver();
      expect(c.read(trackingProvider).currentSteps, 20);
      await n.stopTracking();
      c.dispose();
    });

    test('steps before the run starts are not counted', () async {
      final c = makeContainer();
      final n = c.read(trackingProvider.notifier);
      await deliver();
      _steps.add(7000);
      _steps.add(7500);
      await deliver();
      expect(await n.startTracking(), isTrue);
      _steps.add(7510);
      await deliver();
      expect(c.read(trackingProvider).currentSteps, 10);
      await n.stopTracking();
      c.dispose();
    });
  });

  group('finishing', () {
    test('a brisk effort is a run with whole-run average pace', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          // 2 km in 10 minutes = 12 km/h, 5 min/km.
          for (var i = 0; i <= 40; i++) {
            loc.fix(i * 50.0);
            async.elapse(const Duration(seconds: 15));
          }
          final run = settle(async, n.stopTracking());
          expect(run.type, 'run');
          expect(run.durationSeconds, 615);
          expect(run.avgPace, closeTo(615 / 60 / 2, 0.01));
          expect(run.avgSpeedKmH, closeTo(2 / (615 / 3600), 0.01));
          expect(c.read(trackingProvider).status, TrackingStatus.stopped);
          expect(loc.stops, 1);
          c.dispose();
        }));

    test('a slow effort is saved as a walk', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          // 1 km in 12 minutes = 5 km/h.
          for (var i = 0; i <= 20; i++) {
            loc.fix(i * 50.0);
            async.elapse(const Duration(seconds: 36));
          }
          final run = settle(async, n.stopTracking());
          expect(run.type, 'walk');
          c.dispose();
        }));

    test('a run with no distance has zero pace, not infinity', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 40));
          final run = settle(async, n.stopTracking());
          expect(run.avgPace, 0);
          expect(run.type, 'run');
          expect(TrackingNotifier.isTooShort(run), isTrue);
          // Saving must still work: toMap can't contain NaN or infinity.
          expect(() => run.toMap(), returnsNormally);
          c.dispose();
        }));

    test('the checkpoint survives stop (until saved) and reset clears it', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fix(0);
          loc.fix(100);
          n.pauseTracking();
          settle(async, n.stopTracking());
          expect(checkpoints.saved, isNotNull);
          n.reset();
          async.flushMicrotasks();
          expect(checkpoints.saved, isNull);
          expect(c.read(trackingProvider).status, TrackingStatus.notStarted);
          expect(c.read(trackingProvider).distanceMeters, 0);
          c.dispose();
        }));

    test('timers stop with the run, so nothing ticks afterwards', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 20));
          settle(async, n.stopTracking());
          final saves = checkpoints.saves;
          async.elapse(const Duration(minutes: 5));
          expect(checkpoints.saves, saves);
          expect(c.read(trackingProvider).durationSeconds, 20);
          c.dispose();
        }));
  });

  group('losing location', () {
    test('a stream error pauses the run with a notice, and resume restarts tracking', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fixes.addError(PlatformException(code: 'PERMISSION_DENIED'));
          async.flushMicrotasks();
          expect(c.read(trackingProvider).status, TrackingStatus.paused);
          expect(c.read(trackingProvider).notice, TrackingNotice.locationLost);
          n.clearNotice();
          expect(c.read(trackingProvider).notice, isNull);

          loc.permission = false;
          expect(settle(async, n.resumeTracking()), isFalse);
          expect(c.read(trackingProvider).status, TrackingStatus.paused);

          loc.permission = true;
          expect(settle(async, n.resumeTracking()), isTrue);
          expect(loc.starts, 2);
          loc.fix(0);
          loc.fix(80);
          async.flushMicrotasks();
          expect(c.read(trackingProvider).distanceMeters, closeTo(80, 0.5));
          c.dispose();
        }));
  });

  group('recovery', () {
    RunCheckpoint checkpoint() => RunCheckpoint(
          startTime: DateTime(2026, 12, 1, 7),
          elapsed: const Duration(minutes: 10),
          route: [const LatLng(0, 0), LatLng(1000 / 111195, 0)],
          distanceMeters: 1000,
          steps: 1200,
          calories: 80,
          splits: SplitRecorder(1000)..update(1000, 600),
        );

    test('a saved run comes back paused, with a notice', () => inFakeTime((async) {
          checkpoints.saved = checkpoint();
          final c = makeContainer();
          async.flushMicrotasks();
          final s = c.read(trackingProvider);
          expect(s.status, TrackingStatus.paused);
          expect(s.notice, TrackingNotice.runRecovered);
          expect(s.distanceMeters, 1000);
          expect(s.durationSeconds, 600);
          expect(s.currentSteps, 1200);
          expect(s.routePoints, hasLength(2));
          expect(loc.starts, 0, reason: 'nothing tracks until the user resumes');
          c.dispose();
        }));

    test('resuming a recovered run restarts tracking and continues every counter', () => inFakeTime((async) {
          checkpoints.saved = checkpoint();
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          async.flushMicrotasks();
          expect(settle(async, n.resumeTracking()), isTrue);
          expect(loc.starts, 1);
          // The runner is somewhere else now: that distance doesn't count.
          loc.fix(3000);
          loc.fix(3500);
          async.elapse(const Duration(seconds: 60));
          final s = c.read(trackingProvider);
          expect(s.distanceMeters, closeTo(1500, 1));
          expect(s.durationSeconds, 660);
          final run = settle(async, n.stopTracking());
          expect(run.startTime, DateTime(2026, 12, 1, 7));
          expect(run.splits.first.durationSeconds, 600);
          expect(run.splits[1].distanceMeters, closeTo(500, 1));
          c.dispose();
        }));

    test('finishing a recovered run without resuming keeps its numbers', () => inFakeTime((async) {
          checkpoints.saved = checkpoint();
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          async.flushMicrotasks();
          async.elapse(const Duration(minutes: 5));
          final run = settle(async, n.stopTracking());
          expect(run.durationSeconds, 600);
          expect(run.distanceMeters, 1000);
          expect(run.steps, 1200);
          c.dispose();
        }));

    test('no checkpoint means a normal idle start', () => inFakeTime((async) {
          final c = makeContainer();
          async.flushMicrotasks();
          expect(c.read(trackingProvider).status, TrackingStatus.notStarted);
          expect(c.read(trackingProvider).notice, isNull);
          c.dispose();
        }));
  });

  group('samples', () {
    test('every 5 s while active, at the pause point, and a new segment after resume', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fix(0);
          async.elapse(const Duration(seconds: 12));
          n.pauseTracking(); // at 12 s
          async.elapse(const Duration(minutes: 1));
          settle(async, n.resumeTracking());
          async.elapse(const Duration(seconds: 8)); // timer ticks at 15 and 20 s of activity
          final run = settle(async, n.stopTracking());
          final samples = run.samples!;
          expect(samples.samples.map((s) => s.t), [0, 5, 10, 12, 15, 20]);
          expect(samples.segmentStarts, [4]);
          c.dispose();
        }));

    test('end on the run totals, and only ever grow', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          for (var i = 0; i <= 25; i++) {
            loc.fix(i * 30.0); // 10.8 km/h
            async.elapse(const Duration(seconds: 10));
          }
          async.elapse(const Duration(seconds: 3));
          final run = settle(async, n.stopTracking());
          final samples = run.samples!.samples;
          expect(samples.last.t, run.durationSeconds);
          expect(samples.last.d, run.distanceMeters);
          expect(samples.last.kcal, run.caloriesEstimate);
          expect(samples.last.steps, run.steps);
          for (var i = 1; i < samples.length; i++) {
            expect(samples[i].t, greaterThan(samples[i - 1].t));
            expect(samples[i].d, greaterThanOrEqualTo(samples[i - 1].d));
            expect(samples[i].kcal, greaterThanOrEqualTo(samples[i - 1].kcal));
          }
          c.dispose();
        }));

    test('finishing while paused still ends on the totals, without a duplicate', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          for (var i = 0; i <= 7; i++) {
            loc.fix(i * 30.0);
            async.elapse(const Duration(seconds: 3));
          }
          n.pauseTracking();
          async.elapse(const Duration(seconds: 30));
          final run = settle(async, n.stopTracking());
          final samples = run.samples!.samples;
          expect(samples.where((s) => s.t == run.durationSeconds), hasLength(1));
          expect(samples.last.kcal, run.caloriesEstimate);
          c.dispose();
        }));

    test('carry altitude from good fixes and give the run its elevation gain', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          // 80 fixes, 14 m apart, climbing 0.75 m each: 60 m up.
          for (var i = 0; i < 80; i++) {
            loc.fix(i * 14.0, altitude: 100 + i * 0.75);
            loc.fix(i * 14.0 + 1, accuracy: 60, altitude: 9000); // too inaccurate to trust
            async.elapse(const Duration(seconds: 5));
          }
          final run = settle(async, n.stopTracking());
          final alts = run.samples!.samples.map((s) => s.alt).whereType<double>();
          expect(alts, isNotEmpty);
          expect(alts.every((a) => a < 200), isTrue);
          expect(run.elevationGainMeters, inInclusiveRange(52, 60));
          c.dispose();
        }));

    test('no altitude from the platform means no elevation gain', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fix(0);
          async.elapse(const Duration(seconds: 30));
          final run = settle(async, n.stopTracking());
          expect(run.samples!.samples.every((s) => s.alt == null), isTrue);
          expect(run.elevationGainMeters, isNull);
          c.dispose();
        }));

    test('are checkpointed, and a recovered run continues them in a new segment', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fix(0);
          async.elapse(const Duration(seconds: 20));
          final saved = checkpoints.saved!;
          expect(saved.samples!.length, greaterThanOrEqualTo(2));
          c.dispose();

          // The app is killed and relaunched.
          checkpoints.saved = saved;
          final c2 = makeContainer();
          final n2 = c2.read(trackingProvider.notifier);
          async.flushMicrotasks();
          settle(async, n2.resumeTracking());
          async.elapse(const Duration(seconds: 10));
          final run = settle(async, n2.stopTracking());
          expect(run.samples!.length, greaterThan(saved.samples!.length));
          expect(run.samples!.segmentStarts, [saved.samples!.length]);
          c2.dispose();
        }));

    test('a run recovered from a checkpoint without samples is saved without them', () => inFakeTime((async) {
          checkpoints.saved = RunCheckpoint(
            startTime: DateTime(2026, 12, 1, 7),
            elapsed: const Duration(minutes: 10),
            route: const [LatLng(0, 0)],
            distanceMeters: 1000,
            steps: 0,
            calories: 80,
            splits: SplitRecorder(1000),
          );
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          async.flushMicrotasks();
          settle(async, n.resumeTracking());
          async.elapse(const Duration(seconds: 30));
          expect(checkpoints.saved!.samples, isNull);
          final run = settle(async, n.stopTracking());
          expect(run.samples, isNull);
          expect(run.elevationGainMeters, isNull);
          c.dispose();
        }));

    test('a new run after a reset starts with fresh samples', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 30));
          settle(async, n.stopTracking());
          n.reset();
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 5));
          final run = settle(async, n.stopTracking());
          expect(run.samples!.samples.map((s) => s.t), [0, 5]);
          expect(run.samples!.segmentStarts, isEmpty);
          c.dispose();
        }));
  });

  group('notification', () {
    /// Running at 10.8 km/h for [seconds]: 6 m every 2 s.
    void jog(FakeAsync async, int seconds, {double from = 0}) {
      for (var t = 0; t < seconds; t += 2) {
        loc.fix(from + t * 3.0);
        async.elapse(const Duration(seconds: 2));
      }
    }

    test('starts with a ticking clock and just distance and speed in the text', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          expect(loc.notifications.single, '0.00 km · -- km/h');
          expect(loc.notificationRunning.single, isTrue);
          expect(loc.notificationElapsed.single, Duration.zero);
          c.dispose();
        }));

    test('in the background: refreshed at most every 30 s', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          n.debugSetAppVisible(true);
          n.debugSetAppVisible(false); // leaving the app refreshes once
          loc.clearNotifications();
          jog(async, 120);
          // The 5 s tick would allow 24; the throttle lets through one per 30 s.
          expect(loc.notifications, hasLength(4));
          expect(loc.notificationRunning.every((r) => r), isTrue);
          expect(loc.notificationElapsed.map((e) => e.inSeconds), [30, 60, 90, 120]);
          c.dispose();
        }));

    test('in the app: no routine updates; leaving the app refreshes once', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          n.debugSetAppVisible(true);
          loc.clearNotifications();
          jog(async, 90);
          expect(loc.notifications, isEmpty);
          n.debugSetAppVisible(false);
          expect(loc.notifications.single, startsWith('0.26 km · '));
          c.dispose();
        }));

    test('unchanged text is not sent again', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          n.debugSetAppVisible(false);
          loc.clearNotifications();
          loc.fix(0);
          async.elapse(const Duration(minutes: 3)); // standing still: "0.00 km · -- km/h"
          expect(loc.notifications, isEmpty);
          c.dispose();
        }));

    test('pause and resume always go out; the clock stops while paused', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          n.debugSetAppVisible(true); // even with the app open
          loc.fix(0);
          async.elapse(const Duration(seconds: 12));
          n.pauseTracking();
          expect(loc.notifications.last, 'Paused · 00:12 · 0.00 km');
          expect(loc.notificationRunning.last, isFalse);
          async.elapse(const Duration(minutes: 1));
          settle(async, n.resumeTracking());
          expect(loc.notificationRunning.last, isTrue);
          expect(loc.notificationElapsed.last, const Duration(seconds: 12));
          c.dispose();
        }));

    test('follows the app language and the unit', () => inFakeTime((async) {
          final c = makeContainer(locale: const Locale('de'), miles: true);
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fix(0);
          loc.fix(500);
          async.elapse(const Duration(seconds: 5));
          n.debugSetAppVisible(true);
          n.debugSetAppVisible(false);
          expect(loc.notifications.last, startsWith('0,31 mi · '));
          n.pauseTracking();
          expect(loc.notifications.last, 'Pausiert · 00:05 · 0,31 mi');
          expect(loc.notificationTitles.last, 'Stride zeichnet deine Aktivität auf',
              reason: 'the title follows the app language, not the phone\'s');
          c.dispose();
        }));
  });

  group('pauses on the route', () {
    test('a manual pause breaks the route and remembers the clock time paused', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fix(0);
          loc.fix(100);
          async.elapse(const Duration(seconds: 12));
          n.pauseTracking();
          async.elapse(const Duration(minutes: 1));
          settle(async, n.resumeTracking());
          loc.fix(600); // went 500 m while paused
          loc.fix(700);
          async.elapse(const Duration(seconds: 8));
          expect(c.read(trackingProvider).routeBreaks, [2]);
          final run = settle(async, n.stopTracking());
          expect(run.samples!.routeBreaks, [2]);
          expect(run.samples!.pausedBefore, [60]);
          expect(run.distanceMeters, closeTo(200, 0.5));
          c.dispose();
        }));

    test('an auto-pause does not break the route', () => inFakeTime((async) {
          prefs.setBool('autoPause', true);
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          for (var i = 0; i < 10; i++) {
            loc.fix(i * 6.0);
            async.elapse(const Duration(seconds: 2));
          }
          async.elapse(const Duration(seconds: 30));
          expect(c.read(trackingProvider).autoPaused, isTrue);
          loc.fix(66);
          loc.fix(72);
          async.elapse(const Duration(seconds: 2));
          final run = settle(async, n.stopTracking());
          expect(run.samples!.routeBreaks, isEmpty);
          c.dispose();
        }));
  });

  group('voice', () {
    test('the speech engine only starts when spoken updates are on', () => inFakeTime((async) {
          prefs.setBool('spokenUpdates', false);
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          expect(speech.prepared, 0);
          c.read(spokenUpdatesProvider.notifier).set(true); // switched on mid-run
          async.flushMicrotasks();
          expect(speech.prepared, 1);
          for (var m = 0.0; m <= 1100; m += 50) {
            loc.fix(m);
            async.elapse(const Duration(seconds: 15));
          }
          expect(speech.spoken.single, startsWith('1 kilometre.'));
          c.dispose();
        }));

    test('muting stops the voice at once', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          c.read(spokenUpdatesProvider.notifier).set(false);
          expect(speech.stopped, 1);
          c.dispose();
        }));

    test('headphones-only is passed on with every phrase', () => inFakeTime((async) {
          prefs.setBool('spokenHeadphonesOnly', true);
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          for (var m = 0.0; m <= 1100; m += 50) {
            loc.fix(m);
            async.elapse(const Duration(seconds: 15));
          }
          expect(speech.spoken, isNotEmpty);
          expect(speech.lastHeadphonesOnly, isTrue);
          c.dispose();
        }));
  });

  group('interruptions', () {
    test('a normal run is not interrupted; a restored one is', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 40));
          settle(async, n.stopTracking());
          expect(n.lastRunInterrupted, isFalse);
          c.dispose();

          checkpoints.saved = RunCheckpoint(
            startTime: DateTime(2026, 12, 1, 7),
            elapsed: const Duration(minutes: 10),
            route: const [LatLng(0, 0)],
            distanceMeters: 1000,
            steps: 0,
            calories: 80,
            splits: SplitRecorder(1000),
          );
          final c2 = makeContainer();
          final n2 = c2.read(trackingProvider.notifier);
          async.flushMicrotasks();
          expect(n2.lastRunInterrupted, isTrue);
          c2.dispose();
        }));

    test('losing location interrupts the run', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          loc.fixes.addError(Exception('gone'));
          async.flushMicrotasks();
          expect(n.lastRunInterrupted, isTrue);
          c.dispose();
        }));
  });

  group('disposal', () {
    test('the voice is freed when a run ends, and again on reset', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 40));
          settle(async, n.stopTracking());
          expect(speech.released, 1);
          n.reset();
          expect(speech.released, 2);
          c.dispose();
        }));

    test('disposing mid-run stops the service, the timers and the voice', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 10));
          final updates = loc.notifications.length;
          c.dispose();
          async.flushMicrotasks();
          expect(loc.stops, 1);
          expect(speech.released, greaterThanOrEqualTo(1));
          async.elapse(const Duration(minutes: 2));
          expect(loc.notifications, hasLength(updates), reason: 'no timer survives');
          expect(async.periodicTimerCount, 0);
        }));

    test('disposing when idle leaves the service alone', () => inFakeTime((async) {
          final c = makeContainer();
          async.flushMicrotasks();
          c.dispose();
          expect(loc.stops, 0);
        }));
  });

  group('spoken updates', () {
    /// 50 m every 15 s (12 km/h) up to [meters].
    void runTo(FakeAsync async, double meters, {double from = 0}) {
      for (var m = from; m <= meters; m += 50) {
        loc.fix(m);
        async.elapse(const Duration(seconds: 15));
      }
    }

    test('at each kilometre: distance, time and that split\'s speed', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          runTo(async, 1100);
          // 20 steps of "50 m" are 999.999 m on the globe, so the kilometre
          // completes with the next fix: 1050 m at 315 s, 11.4 km/h.
          expect(speech.spoken, ['1 kilometre. Time 5 minutes 15. Speed 11.4 kilometres per hour.']);
          c.dispose();
        }));

    test('pace and miles follow the settings', () => inFakeTime((async) {
          prefs.setString('speedDisplay', 'pace');
          final c = makeContainer(miles: true);
          settle(async, c.read(trackingProvider.notifier).startTracking());
          runTo(async, 1700);
          // Fixes every 50 m: the mile completes with the fix at 1650 m, 495 s in.
          expect(speech.spoken.single, '1 mile. Time 8 minutes 15. Pace 8 minutes 15 per mile.');
          c.dispose();
        }));

    test('the switch is respected, even mid-run', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          c.read(spokenUpdatesProvider.notifier).set(false);
          runTo(async, 1100);
          expect(speech.spoken, isEmpty);
          c.read(spokenUpdatesProvider.notifier).set(true);
          runTo(async, 2100, from: 1150);
          expect(speech.spoken.single, startsWith('2 kilometres.'));
          c.dispose();
        }));

    test('nothing is spoken while paused', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          runTo(async, 950);
          n.pauseTracking();
          runTo(async, 1500, from: 1000);
          expect(speech.spoken, isEmpty);
          c.dispose();
        }));

    test('a summary at the finish, but not for a run too short to keep', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          runTo(async, 1100);
          settle(async, n.stopTracking());
          expect(speech.spoken.last, startsWith('Finished. 1.10 kilometres in 5 minutes 45.'));
          n.reset();

          speech.spoken.clear();
          settle(async, n.startTracking());
          async.elapse(const Duration(seconds: 10));
          settle(async, n.stopTracking());
          expect(speech.spoken, isEmpty);
          c.dispose();
        }));

    test('without the app language\'s voice, phrases fall back to English', () => inFakeTime((async) {
          speech.voice = 'en';
          final c = makeContainer(locale: const Locale('de'));
          settle(async, c.read(trackingProvider.notifier).startTracking());
          runTo(async, 1100);
          expect(speech.spoken.single, startsWith('1 kilometre.'));
          expect(loc.notifications.last, contains(','), reason: 'the notification stays in German');
          c.dispose();
        }));

    test('in the app language when its voice is there', () => inFakeTime((async) {
          speech.voice = 'de';
          final c = makeContainer(locale: const Locale('de'));
          settle(async, c.read(trackingProvider.notifier).startTracking());
          runTo(async, 1100);
          expect(speech.spoken.single, '1 Kilometer. Zeit 5 Minuten 15. Tempo 11,4 Kilometer pro Stunde.');
          c.dispose();
        }));

    test('no voice on the phone means silence, not errors', () => inFakeTime((async) {
          speech.voice = null;
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          runTo(async, 1100);
          expect(speech.spoken, isEmpty);
          c.dispose();
        }));
  });

  group('auto-pause', () {
    setUp(() => prefs.setBool('autoPause', true));

    /// Running at 10.8 km/h: 6 m every 2 s, from [from] metres, [count] fixes.
    double run(FakeAsync async, {double from = 0, int count = 30}) {
      var m = from;
      for (var i = 0; i < count; i++) {
        m = from + i * 6.0;
        loc.fix(m);
        async.elapse(const Duration(seconds: 2));
      }
      return m;
    }

    test('stop at a traffic light, then go: paused 8 s after stopping, distance kept', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          // The last fix (58 s, 174 m) lands just after that second's check,
          // so the first check that sees it is at 59 s. The fake pedometer
          // reports no steps, so auto-pause waits 20 s (a dropout looks the
          // same as stopping without a step counter).
          final stoppedAt = run(async);
          async.elapse(const Duration(seconds: 18)); // 78 s
          expect(c.read(trackingProvider).status, TrackingStatus.active);
          async.elapse(const Duration(seconds: 1)); // 79 s: 20 s without moving
          var s = c.read(trackingProvider);
          expect(s.status, TrackingStatus.paused);
          expect(s.autoPaused, isTrue);
          expect(speech.spoken.last, 'Paused.');
          expect(loc.notifications.last, startsWith('Auto-paused · 01:19'));

          async.elapse(const Duration(seconds: 11)); // the light is red until 90 s
          expect(c.read(trackingProvider).durationSeconds, 79, reason: 'auto-paused time is not counted');

          final end = run(async, from: stoppedAt + 12, count: 6); // 12 m on: resumes at once
          s = c.read(trackingProvider);
          expect(s.status, TrackingStatus.active);
          expect(s.autoPaused, isFalse);
          expect(speech.spoken.last, 'Resumed.');
          // No gap: the 12 m from the pause point count.
          expect(s.distanceMeters, closeTo(end, 1));
          expect(s.durationSeconds, 79 + 12);
          c.dispose();
        }));

    test('a slow walk never triggers it', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          for (var i = 0; i < 40; i++) {
            loc.fix(i * 3.4); // about 3 km/h
            async.elapse(const Duration(seconds: 4));
          }
          expect(c.read(trackingProvider).status, TrackingStatus.active);
          c.dispose();
        }));

    test('standing at the start waiting for GPS does not pause the run', () => inFakeTime((async) {
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          loc.fix(0);
          async.elapse(const Duration(seconds: 40));
          expect(c.read(trackingProvider).status, TrackingStatus.active);
          c.dispose();
        }));

    test('off by default', () => inFakeTime((async) {
          prefs.remove('autoPause');
          final c = makeContainer();
          settle(async, c.read(trackingProvider.notifier).startTracking());
          run(async);
          async.elapse(const Duration(seconds: 60));
          expect(c.read(trackingProvider).status, TrackingStatus.active);
          c.dispose();
        }));

    test('a manual pause during auto-pause is never auto-resumed', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          final stoppedAt = run(async);
          async.elapse(const Duration(seconds: 20));
          expect(c.read(trackingProvider).autoPaused, isTrue);

          n.pauseTracking();
          expect(c.read(trackingProvider).status, TrackingStatus.paused);
          expect(c.read(trackingProvider).autoPaused, isFalse);
          expect(loc.notifications.last, startsWith('Paused · '));

          run(async, from: stoppedAt + 50, count: 5);
          expect(c.read(trackingProvider).status, TrackingStatus.paused);

          // Resuming by hand after a manual pause doesn't count the gap.
          settle(async, n.resumeTracking());
          run(async, from: stoppedAt + 500, count: 3);
          expect(c.read(trackingProvider).distanceMeters, closeTo(stoppedAt + 12, 1));
          c.dispose();
        }));

    test('resuming by hand from an auto-pause keeps the distance', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          final stoppedAt = run(async);
          async.elapse(const Duration(seconds: 20));
          expect(c.read(trackingProvider).autoPaused, isTrue);
          settle(async, n.resumeTracking());
          loc.fix(stoppedAt + 8);
          async.flushMicrotasks();
          expect(c.read(trackingProvider).distanceMeters, closeTo(stoppedAt + 8, 1));
          c.dispose();
        }));

    test('auto-pause and resume leave one continuous stretch of samples', () => inFakeTime((async) {
          final c = makeContainer();
          final n = c.read(trackingProvider.notifier);
          settle(async, n.startTracking());
          final stoppedAt = run(async);
          async.elapse(const Duration(seconds: 25));
          expect(c.read(trackingProvider).autoPaused, isTrue);
          run(async, from: stoppedAt + 12, count: 5);
          final finished = settle(async, n.stopTracking());
          expect(finished.samples!.segmentStarts, isEmpty);
          final t = finished.samples!.samples.map((x) => x.t).toList();
          expect(t, orderedEquals([...t]..sort()));
          c.dispose();
        }));
  });

  test('saving stores the run and clears the checkpoint', () async {
    final c = makeContainer();
    final n = c.read(trackingProvider.notifier);
    await (await LocalDatabase.instance.database).delete('activities');
    expect(await n.startTracking(), isTrue);
    loc.fix(0);
    loc.fix(120);
    await Future<void>.delayed(Duration.zero);
    final run = await n.stopTracking();
    await n.saveActivity(run);
    final rows = await LocalDatabase.instance.getActivities();
    expect(rows.single['id'], run.id);
    final saved = ActivityModel.fromMap(rows.single);
    expect(saved.distanceMeters, closeTo(120, 0.5));
    expect(saved.samples, isNotNull, reason: 'samples are stored with the run');
    expect(saved.samples!.samples.last.d, closeTo(120, 0.5));
    expect(checkpoints.saved, isNull);
    c.dispose();
  });
}
