import 'dart:async';
import 'package:clock/clock.dart';
import 'dart:io';
import 'dart:ui' show Locale, PlatformDispatcher;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/providers/native_location_service.dart';
import 'package:pedometer/pedometer.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/split.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';
import 'package:stride/features/tracking/models/run_samples.dart';
import 'package:stride/features/tracking/data/run_checkpoint.dart';
import 'package:stride/features/tracking/data/speech_service.dart';
import 'package:stride/features/tracking/domain/auto_pause.dart';
import 'package:stride/features/tracking/domain/calories.dart';
import 'package:stride/features/tracking/domain/run_announcer.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';

enum TrackingStatus { notStarted, active, paused, stopped }

/// One-off messages for the UI to show (and then clear); the UI words them.
enum TrackingNotice { runRecovered, locationLost }

class TrackingState {
  final TrackingStatus status;
  final List<LatLng> routePoints;

  /// Indices of [routePoints] that start a new stretch after a pause; the
  /// map doesn't draw a line into them.
  final List<int> routeBreaks;
  final double distanceMeters;
  final int durationSeconds;
  final DateTime? startTime;
  final LatLng? currentLocation;
  final int currentSteps;
  final TrackingNotice? notice;
  final double speedKmH;
  final double caloriesEstimate;

  /// Paused by auto-pause (the runner stopped), not by the user. Only with
  /// [TrackingStatus.paused].
  final bool autoPaused;

  TrackingState({
    this.status = TrackingStatus.notStarted,
    this.routePoints = const [],
    this.routeBreaks = const [],
    this.distanceMeters = 0.0,
    this.durationSeconds = 0,
    this.startTime,
    this.currentLocation,
    this.currentSteps = 0,
    this.notice,
    this.speedKmH = 0.0,
    this.caloriesEstimate = 0.0,
    this.autoPaused = false,
  });

  TrackingState copyWith({
    TrackingStatus? status,
    List<LatLng>? routePoints,
    List<int>? routeBreaks,
    double? distanceMeters,
    int? durationSeconds,
    DateTime? startTime,
    LatLng? currentLocation,
    int? currentSteps,
    TrackingNotice? notice,
    bool clearNotice = false,
    double? speedKmH,
    double? caloriesEstimate,
    bool? autoPaused,
  }) {
    return TrackingState(
      status: status ?? this.status,
      routePoints: routePoints ?? this.routePoints,
      routeBreaks: routeBreaks ?? this.routeBreaks,
      distanceMeters: distanceMeters ?? this.distanceMeters,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      startTime: startTime ?? this.startTime,
      currentLocation: currentLocation ?? this.currentLocation,
      currentSteps: currentSteps ?? this.currentSteps,
      notice: clearNotice ? null : (notice ?? this.notice),
      speedKmH: speedKmH ?? this.speedKmH,
      caloriesEstimate: caloriesEstimate ?? this.caloriesEstimate,
      autoPaused: autoPaused ?? this.autoPaused,
    );
  }

  double get distanceKm => distanceMeters / 1000.0;

  // Speed in km/h over roughly the last minute, recomputed every 10 s (see
  // TrackingNotifier._tickSpeed) rather than per fix, to avoid jitter.
  double get currentSpeed => speedKmH;

  String get formattedDuration {
    final hours = durationSeconds ~/ 3600;
    final minutes = (durationSeconds % 3600) ~/ 60;
    final seconds = durationSeconds % 60;
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  
  String get formattedSpeed {
    if (currentSpeed == 0) return "0.0";
    return currentSpeed.toStringAsFixed(1);
  }
}

class TrackingNotifier extends Notifier<TrackingState> {
  StreamSubscription<LocationFix>? _positionSubscription;
  StreamSubscription<StepCount>? _stepSubscription;
  /// The one timer while tracking: ticks every second; the 5 s and 10 s
  /// work runs from elapsed moving time, in a fixed order (see [_onTick]).
  Timer? _ticker;
  int _lastSampleSlot = 0;
  int _lastCheckpointSlot = 0;

  /// The run was restored after the app was killed, or lost location part
  /// way: not a moment to ask for a review.
  bool _interrupted = false;
  bool get lastRunInterrupted => _interrupted;

  RouteRecorder _route = RouteRecorder();
  final RollingSpeed _speed = RollingSpeed();

  // Steps are counted from the device counter's deltas while active only,
  // so steps taken while paused never reach the run.
  int? _lastRawSteps;
  int _runSteps = 0;

  // Duration is derived from wall-clock time rather than counted by the
  // Timer tick, since the OS can suspend Dart timers while the app is
  // backgrounded/the device is locked — ticks would be lost, but elapsed
  // real time is always correct once the app resumes.
  DateTime? _lastResumedAt;
  Duration _accumulatedDuration = Duration.zero;

  // Splits use the unit chosen when the run starts, so a mid-run toggle
  // can't mix km and mile legs.
  SplitRecorder _splits = SplitRecorder(1000);

  int _lastCaloriesTickSeconds = 0;

  // Samples every 5 s while active, for the run breakdown. Altitude comes
  // from the latest usable fix since the last (re)start.
  SampleRecorder _samples = SampleRecorder();
  double? _lastAltitude;

  final AutoPauseDetector _autoPause = AutoPauseDetector();

  /// Notification wording in the app language, and spoken wording in the
  /// voice's language (English if the app language's voice is missing;
  /// null until a voice is ready, or if there's none).
  RunAnnouncer _text = RunAnnouncer.forLocale(const Locale('en'));
  RunAnnouncer? _speechText;

  /// The notification's stats are refreshed at most this often, and only
  /// while the app is in the background (in the app, the screen shows them).
  /// The time ticks on its own (a system chronometer), so nothing is lost.
  static const Duration notificationRefresh = Duration(seconds: 30);
  String? _lastNotificationText;
  DateTime? _lastNotificationAt;
  bool _appVisible = false;
  AppLifecycleListener? _lifecycle;

  /// False for a run restored from a checkpoint written before samples
  /// existed: a breakdown of only its tail would mislead, so it's saved
  /// without samples, like a run from before 1.2.
  bool _sampling = true;

  /// Below this distance, speed reads 0 rather than GPS noise.
  static const double _minDistanceForSpeedMeters = 20.0;

  /// Runs averaging below this speed are saved as walks.
  static const double walkMaxAvgSpeedKmH = 6.5;

  RunCheckpointStore get _checkpoints => ref.read(runCheckpointStoreProvider);

  bool get _inRun =>
      state.status == TrackingStatus.active || state.status == TrackingStatus.paused;

  Duration _currentElapsed() {
    if (_lastResumedAt == null) return _accumulatedDuration;
    return _accumulatedDuration + clock.now().difference(_lastResumedAt!);
  }

  void _tickDuration() {
    state = state.copyWith(durationSeconds: _currentElapsed().inSeconds);
  }

  void _recordSample() {
    if (!_sampling) return;
    _samples.record(RunSample(
      t: _currentElapsed().inSeconds,
      d: _route.distanceMeters,
      kcal: state.caloriesEstimate,
      alt: _lastAltitude,
      steps: _runSteps,
    ));
  }

  /// Every 5 s (with the sample): speed over the last minute, and calories
  /// for the time since the previous tick (see `activityCalories`).
  void _tickSpeed() {
    final elapsed = _currentElapsed().inSeconds;
    final tickSeconds = elapsed - _lastCaloriesTickSeconds;
    _lastCaloriesTickSeconds = elapsed;

    final rolling = _speed.add(elapsed, state.distanceMeters);
    final speedKmH = state.distanceMeters < _minDistanceForSpeedMeters ? 0.0 : rolling;

    final profile = ref.read(profileProvider).value;
    final tickCalories = activityCalories(
      speedKmH: speedKmH,
      seconds: tickSeconds.toDouble(),
      body: bodyOf(profile),
    );

    state = state.copyWith(
      speedKmH: speedKmH,
      caloriesEstimate: state.caloriesEstimate + tickCalories,
    );
  }

  @override
  TrackingState build() {
    _appVisible = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(onStateChange: _onAppLifecycle);
    // Read now: ref can't be used once disposal has begun.
    final speech = ref.read(speechServiceProvider);
    final location = ref.read(locationServiceProvider);
    ref.onDispose(() {
      // Nothing outlives the notifier: timers, streams, the lifecycle hook,
      // the speech engine, and the foreground service if a run was going.
      // The ticker runs exactly while the service does (state can't be
      // read during disposal).
      final serviceRunning = _ticker != null;
      _lifecycle?.dispose();
      _lifecycle = null;
      _stepSubscription?.cancel();
      _stepSubscription = null;
      _stopSensors();
      speech.release();
      if (serviceRunning) location.stopService();
    });
    // Spoken updates switched on mid-run start the voice; off stops it at once.
    ref.listen<bool>(spokenUpdatesProvider, (previous, on) {
      if (on && _inRun && _speechText == null) _prepareSpeech();
      if (!on) speech.stop();
    });
    _initCurrentLocation();
    _initStepCounter();
    _restoreCheckpoint();
    return TrackingState();
  }

  Future<void> _initStepCounter() async {
    if (Platform.isAndroid) {
      final activityStatus = await Permission.activityRecognition.status;
      if (!activityStatus.isGranted) {
        await Permission.activityRecognition.request();
      }
    }
    if (!ref.mounted) return;

    _stepSubscription ??= Pedometer.stepCountStream.listen((StepCount event) {
      final last = _lastRawSteps;
      _lastRawSteps = event.steps;
      // A lower reading means the counter reset (reboot); just re-baseline.
      if (state.status != TrackingStatus.active || last == null || event.steps < last) return;
      _runSteps += event.steps - last;
      state = state.copyWith(currentSteps: _runSteps);
    }, onError: (e) {
      debugPrint("Pedometer error: $e");
    });
  }

  Future<void> _initCurrentLocation() async {
    final locService = ref.read(locationServiceProvider);
    final pos = await locService.getCurrentPosition();
    if (pos != null && ref.mounted && state.currentLocation == null) {
      state = state.copyWith(currentLocation: LatLng(pos.latitude, pos.longitude));
    }
  }

  /// Brings back a run the app was killed in the middle of, as paused.
  Future<void> _restoreCheckpoint() async {
    final cp = await _checkpoints.load();
    if (cp == null || !ref.mounted || state.status != TrackingStatus.notStarted) return;

    _route = RouteRecorder(
      points: cp.route,
      distanceMeters: cp.distanceMeters,
      breaks: cp.samples?.routeBreaks ?? const [],
    )..markGap();
    _interrupted = true;
    _lastSampleSlot = cp.elapsed.inSeconds ~/ RunSamples.intervalSeconds;
    _lastCheckpointSlot = cp.elapsed.inSeconds ~/ 10;
    _splits = cp.splits;
    _accumulatedDuration = cp.elapsed;
    _lastResumedAt = null;
    _runSteps = cp.steps;
    _lastCaloriesTickSeconds = cp.elapsed.inSeconds;
    _speed.reset();
    final samples = cp.samples;
    _samples = samples == null ? SampleRecorder() : SampleRecorder.from(samples);
    _sampling = samples != null;
    _lastAltitude = null;
    _autoPause.watchForStop(armed: false);
    _prepareRunAnnouncer();

    state = state.copyWith(
      status: TrackingStatus.paused,
      startTime: cp.startTime,
      routePoints: _route.points,
      routeBreaks: _route.breaks,
      distanceMeters: cp.distanceMeters,
      durationSeconds: cp.elapsed.inSeconds,
      currentSteps: cp.steps,
      caloriesEstimate: cp.calories,
      currentLocation: cp.route.isEmpty ? null : cp.route.last,
      notice: TrackingNotice.runRecovered,
    );
  }

  void _saveCheckpoint() {
    if (!_inRun) return;
    _checkpoints.save(RunCheckpoint(
      startTime: state.startTime ?? clock.now(),
      elapsed: _currentElapsed(),
      route: _route.points,
      distanceMeters: _route.distanceMeters,
      steps: _runSteps,
      calories: state.caloriesEstimate,
      splits: _splits,
      samples: _sampling ? _recordedSamples : null,
    ));
  }

  /// The samples so far, with where the route breaks at pauses.
  RunSamples get _recordedSamples => _samples.snapshot.withRouteBreaks(_route.breaks);

  /// Wall-clock seconds paused so far (the run's clock time minus moving time).
  int _pausedSoFar() {
    final start = state.startTime;
    if (start == null) return 0;
    final paused = clock.now().difference(start) - _currentElapsed();
    return paused.isNegative ? 0 : paused.inSeconds;
  }

  /// Permissions, the native location service, timers and the fix stream.
  /// Safe to call again: running pieces are left alone.
  Future<bool> _startSensors() async {
    final locService = ref.read(locationServiceProvider);
    if (!await locService.requestPermission()) return false;

    if (Platform.isAndroid) {
      final notifStatus = await Permission.notification.status;
      if (!notifStatus.isGranted) {
        await Permission.notification.request();
      }

      final isIgnoring = await locService.isIgnoringBatteryOptimizations();
      if (!isIgnoring) {
        final prefs = ref.read(sharedPreferencesProvider);
        if (prefs.getBool('battery_prompt_shown') != true) {
          await prefs.setBool('battery_prompt_shown', true);
          await locService.requestIgnoreBatteryOptimizations();
        }
      }
    }

    if (!await locService.startService()) return false;

    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    _positionSubscription ??= locService.getPositionStream().listen(_onFix, onError: (e) {
      debugPrint("Position stream error: $e");
      _interrupted = true;
      if (state.status == TrackingStatus.active) pauseTracking();
      _positionSubscription?.cancel();
      _positionSubscription = null;
      state = state.copyWith(notice: TrackingNotice.locationLost);
    });
    return true;
  }

  /// Every second while tracking. The clock and auto-pause need a 1 s beat
  /// only while someone can see the screen or auto-pause is on; otherwise
  /// the screen-off run does its work every 5 s. That work runs from moving
  /// time, so delayed or bunched-up timer ticks catch up with one sample,
  /// in a fixed order: calories, then the sample that records them, then
  /// the notification; a checkpoint every 10 s.
  void _onTick() {
    if (state.status == TrackingStatus.paused && state.autoPaused) {
      if (_autoPause.onPausedSteps(now: clock.now(), steps: _lastRawSteps)) _autoResume();
      return;
    }
    if (state.status != TrackingStatus.active) return;
    final perSecond = _appVisible || ref.read(autoPauseProvider);
    if (perSecond) {
      _tickDuration();
      _checkAutoPause();
      if (state.status != TrackingStatus.active) return;
    }
    final elapsed = _currentElapsed().inSeconds;
    final slot = elapsed ~/ RunSamples.intervalSeconds;
    if (slot <= _lastSampleSlot) return;
    _lastSampleSlot = slot;
    if (!perSecond) _tickDuration();
    _tickSpeed();
    _recordSample();
    _updateNotification();
    final checkpointSlot = elapsed ~/ 10;
    if (checkpointSlot > _lastCheckpointSlot) {
      _lastCheckpointSlot = checkpointSlot;
      _saveCheckpoint();
    }
  }

  void _stopSensors() {
    _ticker?.cancel();
    _ticker = null;
    _positionSubscription?.cancel();
    _positionSubscription = null;
  }

  void _onFix(LocationFix fix) {
    // Garbage from the platform (NaN, out of range) never reaches the route.
    final lat = fix.latitude, lng = fix.longitude;
    if (!lat.isFinite || !lng.isFinite || lat.abs() > 90 || lng.abs() > 180) return;
    // While auto-paused, fixes only decide whether the runner is moving
    // again. The fix that resumes the run then counts from the pause point.
    if (state.status == TrackingStatus.paused && state.autoPaused) {
      if (!_autoPause.onPausedFix(now: clock.now(), point: LatLng(lat, lng), accuracy: fix.accuracy)) return;
      _autoResume();
    }
    if (state.status != TrackingStatus.active) return;
    // Altitude from any fix accurate enough for the route, even one the
    // route skips as too close (standing on a hill still has a height).
    final accuracy = fix.accuracy;
    if (fix.altitude != null &&
        (accuracy == null || (accuracy >= 0 && accuracy <= RouteRecorder.maxAccuracyMeters))) {
      _lastAltitude = fix.altitude;
    }
    if (!_route.add(LatLng(lat, lng), accuracy: fix.accuracy)) return;

    final points = _route.points;
    state = state.copyWith(
      currentLocation: points.last,
      routePoints: points,
      routeBreaks: _route.breaks,
      distanceMeters: _route.distanceMeters,
    );

    // A buzz (and a voice) at each km/mi lets runners keep count without looking.
    final elapsed = _currentElapsed().inSeconds;
    if (_splits.update(state.distanceMeters, elapsed)) {
      HapticFeedback.heavyImpact();
      final split = _splits.splits.last;
      _say((t) => t.split(
            number: _splits.splits.length,
            elapsedSeconds: elapsed,
            splitSpeedKmH: split.durationSeconds > 0 ? split.distanceMeters / split.durationSeconds * 3.6 : 0,
            isKm: _splits.unitMeters == 1000,
            mode: ref.read(speedDisplayProvider),
          ));
    }
  }

  // ------------------------------------------------ live text and speech

  /// Readies wording and a voice for this run. The voice loads in the
  /// background; until it's ready, updates are simply not spoken.
  void _prepareRunAnnouncer() {
    final locale = ref.read(appLocaleProvider);
    _text = RunAnnouncer.forLocale(locale);
    _speechText = null;
    // The speech engine only starts when it's wanted (and starts mid-run if
    // spoken updates are switched on then; see build).
    if (ref.read(spokenUpdatesProvider)) _prepareSpeech();
  }

  void _prepareSpeech() {
    final locale = ref.read(appLocaleProvider);
    ref.read(speechServiceProvider).prepare(locale.languageCode).then((tag) {
      if (!ref.mounted || tag == null || !_inRun) return;
      _speechText = tag == locale.languageCode ? _text : RunAnnouncer.forLocale(const Locale('en'));
    });
  }

  /// Speaks [phrase] if spoken updates are on (checked each time, so the
  /// switch works mid-run) and a voice is ready.
  void _say(String Function(RunAnnouncer t) phrase) {
    final text = _speechText;
    if (text == null || !ref.read(spokenUpdatesProvider)) return;
    ref.read(speechServiceProvider).speak(phrase(text), headphonesOnly: ref.read(spokenHeadphonesOnlyProvider));
  }

  void _onAppLifecycle(AppLifecycleState lifecycle) {
    final visible = lifecycle == AppLifecycleState.resumed;
    if (visible == _appVisible) return;
    _appVisible = visible;
    // Leaving the app: bring the notification up to date once. Coming back:
    // the clock may have been ticking every 5 s, so catch it up now.
    if (!visible) {
      _updateNotification(force: true);
    } else if (state.status == TrackingStatus.active) {
      _tickDuration();
    }
  }

  @visibleForTesting
  void debugSetAppVisible(bool visible) =>
      _onAppLifecycle(visible ? AppLifecycleState.resumed : AppLifecycleState.paused);

  /// Live stats in the tracking notification, kept cheap. Routine updates
  /// (from the 5 s sample tick) go out only while the app is in the
  /// background, at most every [notificationRefresh], and only if the text
  /// changed. [force] is for state changes (start, pause, resume, leaving
  /// the app), which always go out so the chronometer starts and stops on time.
  void _updateNotification({bool force = false}) {
    if (!_inRun) return;
    final now = clock.now();
    if (!force) {
      if (_appVisible) return;
      final last = _lastNotificationAt;
      if (last != null && now.difference(last) < notificationRefresh) return;
    }
    final paused = state.status == TrackingStatus.paused;
    final text = _text.notification(
      durationSeconds: _currentElapsed().inSeconds,
      distanceMeters: _route.distanceMeters,
      speedKmH: state.speedKmH,
      isKm: ref.read(isKmProvider),
      mode: ref.read(speedDisplayProvider),
      paused: paused && !state.autoPaused,
      autoPaused: paused && state.autoPaused,
    );
    if (!force && text == _lastNotificationText) return;
    _lastNotificationText = text;
    _lastNotificationAt = now;
    ref.read(locationServiceProvider).updateNotification(
          text,
          title: _text.l10n.notificationTitle,
          elapsed: _currentElapsed(),
          running: !paused,
        );
  }

  // ---------------------------------------------------------- auto-pause

  void _checkAutoPause() {
    if (!ref.read(autoPauseProvider)) return;
    if (_autoPause.shouldPause(now: clock.now(), distanceMeters: _route.distanceMeters, steps: _lastRawSteps)) {
      _pause(auto: true);
      _autoPause.watchForResume(_route.points.isEmpty ? null : _route.points.last);
      _say((t) => t.paused);
    }
  }

  /// Unlike a manual resume, keeps the distance from the pause point: the
  /// runner never deliberately stopped.
  void _autoResume() {
    _lastResumedAt = clock.now();
    state = state.copyWith(status: TrackingStatus.active, autoPaused: false);
    _autoPause.watchForStop(armed: true);
    _say((t) => t.resumed);
    _updateNotification(force: true);
  }

  Future<bool> startTracking() async {
    try {
      _route = RouteRecorder();
      _speed.reset();
      _splits = SplitRecorder(ref.read(isKmProvider) ? 1000 : kmPerMile * 1000);
      _runSteps = 0;
      _accumulatedDuration = Duration.zero;
      _lastCaloriesTickSeconds = 0;
      _samples = SampleRecorder();
      _sampling = true;
      _lastAltitude = null;
      _lastSampleSlot = 0;
      _lastCheckpointSlot = 0;
      _interrupted = false;
      _autoPause.watchForStop(armed: false);

      if (!await _startSensors()) return false;
      _prepareRunAnnouncer();

      final now = clock.now();
      _lastResumedAt = now;
      state = state.copyWith(
        status: TrackingStatus.active,
        startTime: now,
        routePoints: const [],
        routeBreaks: const [],
        distanceMeters: 0,
        durationSeconds: 0,
        currentSteps: 0,
        speedKmH: 0,
        caloriesEstimate: 0,
        autoPaused: false,
      );
      _recordSample();
      _saveCheckpoint();
      _lastNotificationText = null;
      _lastNotificationAt = null;
      _updateNotification(force: true);
      return true;
    } catch (e, st) {
      debugPrint("startTracking error: $e\n$st");
      return false;
    }
  }

  /// A manual pause. During an auto-pause it makes the pause the user's
  /// own, so it's never auto-resumed.
  void pauseTracking() {
    if (state.status == TrackingStatus.paused && state.autoPaused) {
      state = state.copyWith(autoPaused: false);
      _updateNotification(force: true);
      return;
    }
    _pause(auto: false);
  }

  void _pause({required bool auto}) {
    final wasActive = state.status == TrackingStatus.active;
    if (_lastResumedAt != null) {
      _accumulatedDuration += clock.now().difference(_lastResumedAt!);
      _lastResumedAt = null;
    }
    // Close the stretch at the exact pause point.
    if (wasActive) _recordSample();
    state = state.copyWith(
      status: TrackingStatus.paused,
      durationSeconds: _accumulatedDuration.inSeconds,
      autoPaused: auto,
    );
    _saveCheckpoint();
    _updateNotification(force: true);
  }

  void clearNotice() {
    state = state.copyWith(clearNotice: true);
  }

  /// Returns false if tracking couldn't restart (e.g. permission denied
  /// after a restored run, or after permission was lost mid-run).
  Future<bool> resumeTracking() async {
    if (_positionSubscription == null) {
      try {
        if (!await _startSensors()) return false;
      } catch (e) {
        debugPrint("resumeTracking error: $e");
        return false;
      }
    }
    final wasAuto = state.status == TrackingStatus.paused && state.autoPaused;
    if (!wasAuto) {
      // Distance covered while paused isn't part of the run. After an
      // auto-pause the runner never meant to stop, so it carries on.
      _route.markGap();
      _samples.markGap(pausedSeconds: _pausedSoFar());
      _lastAltitude = null;
    }
    _lastResumedAt = clock.now();
    _autoPause.watchForStop(armed: wasAuto);
    state = state.copyWith(status: TrackingStatus.active, autoPaused: false);
    _updateNotification(force: true);
    return true;
  }

  /// Below either threshold a run is probably accidental; the UI asks before
  /// saving it.
  static const double minSaveDistanceMeters = 50;
  static const int minSaveDurationSeconds = 30;

  static bool isTooShort(ActivityModel a) =>
      a.distanceMeters < minSaveDistanceMeters || a.durationSeconds < minSaveDurationSeconds;

  /// Stops tracking and returns the finished run. Nothing is saved until
  /// [saveActivity] is called; the checkpoint stays until then, so a crash
  /// before saving still leaves the run recoverable.
  Future<ActivityModel> stopTracking() async {
    _tickDuration();
    _tickSpeed();
    // After the last calorie tick, so the samples end on the run's totals
    // (and per-zone calories add up to them). Replaces a pause sample at
    // the same second.
    _recordSample();
    state = state.copyWith(status: TrackingStatus.stopped);
    _stopSensors();

    await ref.read(locationServiceProvider).stopService();

    final endTime = clock.now();
    final startTime = state.startTime ?? endTime.subtract(Duration(seconds: state.durationSeconds));
    final distance = state.distanceMeters;
    final duration = state.durationSeconds;
    final avgSpeedKmH = duration > 0 ? (distance / 1000) / (duration / 3600) : 0.0;
    final samples = _sampling ? _recordedSamples : null;

    final run = ActivityModel(
      id: const Uuid().v4(),
      type: avgSpeedKmH > 0 && avgSpeedKmH < walkMaxAvgSpeedKmH ? 'walk' : 'run',
      startTime: startTime,
      endTime: endTime,
      distanceMeters: distance,
      durationSeconds: duration,
      // Minutes per km over the whole run.
      avgPace: distance > 0 ? (duration / 60) / (distance / 1000) : 0.0,
      caloriesEstimate: state.caloriesEstimate,
      routePoints: state.routePoints,
      steps: state.currentSteps,
      splits: _splits.finish(distance, duration),
      splitUnitMeters: _splits.unitMeters,
      samples: samples,
      elevationGainMeters: samples?.elevationGain,
      synced: false,
    );
    if (!isTooShort(run)) {
      _say((t) => t.finish(
            distanceMeters: distance,
            durationSeconds: duration,
            isKm: _splits.unitMeters == 1000,
            mode: ref.read(speedDisplayProvider),
          ));
    }
    // The voice isn't needed until the next run: free it once the finish
    // summary has been said.
    _speechText = null;
    ref.read(speechServiceProvider).release();
    return run;
  }

  Future<void> saveActivity(ActivityModel activity) async {
    await LocalDatabase.instance.insertActivity(activity.toMap());
    await _checkpoints.clear();
    ref.read(syncEngineProvider).syncUnsyncedActivities();
  }

  void reset() {
    _stopSensors();
    _speechText = null;
    ref.read(speechServiceProvider).release();
    _route = RouteRecorder();
    _speed.reset();
    _runSteps = 0;
    _accumulatedDuration = Duration.zero;
    _lastResumedAt = null;
    _lastCaloriesTickSeconds = 0;
    _samples = SampleRecorder();
    _sampling = true;
    _lastAltitude = null;
    state = TrackingState();
    _checkpoints.clear();
    _initCurrentLocation();
  }
}

/// The body measurements calories are estimated from, with the defaults
/// used when the profile has none.
BodyProfile bodyOf(ProfileState? profile) => BodyProfile(
      weightKg: profile?.weight ?? 70.0,
      heightCm: profile?.height ?? 170.0,
      age: profile?.age ?? 25,
      gender: profile?.gender ?? 'Male',
    );

final runCheckpointStoreProvider = Provider<RunCheckpointStore>((ref) => RunCheckpointStore());

/// The language the app speaks and writes notifications in: the one chosen
/// in Settings, else the phone's if the app has it. Overridden in tests.
final appLocaleProvider =
    Provider<Locale>((ref) => ref.watch(appLanguageProvider) ?? appLocaleFor(PlatformDispatcher.instance.locale));

final trackingProvider = NotifierProvider<TrackingNotifier, TrackingState>(() {
  return TrackingNotifier();
});
