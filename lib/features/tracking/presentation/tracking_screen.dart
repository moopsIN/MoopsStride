import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:stride/features/rewards/domain/unlocks.dart';
import 'package:stride/features/rewards/data/run_rewards.dart';
import 'package:stride/features/rewards/domain/badges.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/features/rewards/presentation/badges_screen.dart';
import 'package:stride/features/rewards/providers/rewards_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';
import 'package:stride/theme/brutal_card.dart';
import 'package:stride/core/config/secrets.dart';
import 'package:stride/core/widgets/map_attribution.dart';
import 'package:stride/features/tracking/presentation/run_summary_screen.dart';
import 'package:stride/features/tracking/presentation/hold_to_confirm_button.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/features/profile/presentation/profile_screen.dart';
import 'package:stride/features/progress/providers/progress_provider.dart';
import 'package:stride/features/progress/presentation/progress_screen.dart';
import 'package:stride/features/progress/presentation/weekly_goal_sheet.dart';
import 'package:stride/features/gpx/data/gpx_files.dart';
import 'package:stride/features/gpx/presentation/gpx_import_flow.dart';
import 'package:stride/features/progress/presentation/recap_screen.dart';
import 'package:stride/features/progress/providers/recap_provider.dart';
import 'package:stride/features/progress/domain/weekly_goal.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/theme/app_theme.dart';

class TrackingScreen extends ConsumerStatefulWidget {
  const TrackingScreen({super.key});

  @override
  ConsumerState<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends ConsumerState<TrackingScreen> {
  final MapController _mapController = MapController();

  late final AppLifecycleListener _lifecycle;
  late final GpxFiles _gpxFiles;

  /// Imports a GPX file another app handed to Stride, if there is one.
  Future<void> _takeIncomingGpx() async {
    try {
      final bytes = await _gpxFiles.takeIncoming();
      if (bytes != null && mounted) await importGpxBytes(context, ref, bytes);
    } on GpxReadFailed {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.gpxErrorRead)));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    // Only reached once onboarded, so it's safe to pull here. Catches up on
    // runs recorded offline or on other devices, at start and on resume.
    _lifecycle = AppLifecycleListener(
      onResume: () => ref.read(syncEngineProvider).fullSync(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(progressProvider.notifier).refresh();
      ref.read(syncEngineProvider).fullSync();
      _takeIncomingGpx();
    });
    // A .gpx opened or shared from another app while Stride is running.
    _gpxFiles = ref.read(gpxFilesProvider)..listen(_takeIncomingGpx);
  }

  @override
  void dispose() {
    _gpxFiles.stopListening();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _finishRun() async {
    final notifier = ref.read(trackingProvider.notifier);
    final activity = await notifier.stopTracking();
    if (!mounted) return;

    if (TrackingNotifier.isTooShort(activity) && !await _confirmSaveShortRun()) {
      notifier.reset();
      return;
    }

    // Rewards must never cost a run: if anything in the rewards step fails,
    // the run is still saved and there's simply no celebration.
    var saved = false;
    var unlocks = Unlocks.none;
    try {
      unlocks = await saveRunAndCollectUnlocks(
        run: activity,
        save: () async {
          await notifier.saveActivity(activity);
          saved = true;
        },
        store: ref.read(rewardsSeenStoreProvider),
      );
    } catch (e) {
      debugPrint('Rewards step failed: $e');
      if (!saved) await notifier.saveActivity(activity);
    }
    ref.read(progressProvider.notifier).refresh();
    if (!mounted) return;

    await Navigator.of(context).push(
      MaterialPageRoute(
        // An interrupted run (restored after a kill, or location lost) is no
        // moment to ask for a review.
        builder: (_) => RunSummaryScreen(
          activity: activity,
          unlocks: unlocks,
          mayAskForReview: !notifier.lastRunInterrupted,
        ),
      ),
    );

    if (!mounted) return;
    ref.read(trackingProvider.notifier).reset();
  }

  /// Returns true to save anyway.
  Future<bool> _confirmSaveShortRun() async {
    final save = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.trackingShortRunTitle),
        content: Text(ctx.l10n.trackingShortRunBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.l10n.trackingDiscard)),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(ctx.l10n.trackingSaveAnyway)),
        ],
      ),
    );
    return save == true;
  }

  static const double _idleZoom = 18.0;
  static const double _activeZoom = 19.5;
  bool _hasZoomedForActiveRun = false;
  bool _isMapReady = false;
  bool _centeredOnUser = false;
  /// Bumped when "start run" is tapped so Moop cheers.
  // The start-button Moop's one-shot reactions: a cheer when a run starts,
  // a hop at half the weekly goal and a cheer when it's hit.
  int _moopTick = 0;
  MoopReaction _moopReaction = MoopReaction.cheer;

  /// A goal milestone reaction is scheduled for after this frame.
  bool _milestonePending = false;
  static const _milestoneKey = 'weekly_goal_milestone';

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(trackingProvider);

    ref.listen<TrackingState>(trackingProvider, (previous, next) {
      final notice = next.notice;
      if (notice != null) {
        ref.read(trackingProvider.notifier).clearNotice();
        final message = switch (notice) {
          TrackingNotice.runRecovered => context.l10n.noticeRunRecovered,
          TrackingNotice.locationLost => context.l10n.noticeLocationLost,
        };
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
    });

    // Follow the runner while active; recentre once per run so the user can
    // still pinch-zoom without it snapping back.
    if (state.currentLocation != null && _isMapReady) {
      if (state.status == TrackingStatus.active) {
        final targetZoom = _hasZoomedForActiveRun ? _mapController.camera.zoom : _activeZoom;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _mapController.move(state.currentLocation!, targetZoom);
        });
        _hasZoomedForActiveRun = true;
      } else if (state.status == TrackingStatus.notStarted) {
        _hasZoomedForActiveRun = false;
        // The map is built before the first GPS fix (centred on 0,0, i.e.
        // open ocean); bring it to the user once a fix arrives.
        if (!_centeredOnUser) {
          _centeredOnUser = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _mapController.move(state.currentLocation!, _idleZoom);
          });
        }
      }
    }

    final hasStarted = state.status != TrackingStatus.notStarted;

    // Back mid-run would close the app and lose the run; send the app to the
    // background instead, like Home, so tracking carries on.
    return PopScope(
      canPop: !hasStarted,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _appChannel.invokeMethod('moveToBack').catchError((_) => null);
      },
      child: Scaffold(
      body: NotebookBackground(
        seed: 4,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                hasStarted ? _buildRunHeader(context, state) : _buildHomeHeader(context),
                // A month's or year's recap, early in the next one.
                if (!hasStarted)
                  if (ref.watch(homeRecapProvider) case final recap?) ...[
                    const SizedBox(height: 12),
                    RecapBanner(recap: recap),
                  ],
                const SizedBox(height: 16),
                Expanded(child: _buildMapCard(context, state)),
                // Extra room when idle for Moop perched on the start button.
                SizedBox(height: hasStarted ? 14 : 40),
                // Idle: "start run" sits right under the map, the easiest
                // thing to reach, with the info blocks below it so stray taps
                // near the bottom edge land on them, not on start.
                // Running: live stats above, pause/finish at the bottom.
                if (hasStarted) ...[
                  _buildRunStats(context, state),
                  const SizedBox(height: 18),
                  _buildControls(context, state),
                ] else ...[
                  _buildControls(context, state),
                  const SizedBox(height: 14),
                  _buildHomeBlocks(context),
                ],
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }

  static const _appChannel = MethodChannel('stride/app');

  // ---------------------------------------------------------------- header

  Widget _buildHomeHeader(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_greeting(context.l10n), style: text.headlineLarge),
              const SizedBox(height: 6),
              _LevelChip(rewards: ref.watch(rewardsProvider)),
            ],
          ),
        ),
        BrutalCard(
          width: 52,
          height: 52,
          borderRadius: 26,
          color: c.sage,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const ProfileScreen()),
          ),
          child: Center(child: Moop(size: 36, animate: false, growth: ref.watch(rewardsProvider).moopGrowth)),
        ),
      ],
    );
  }

  Widget _buildRunHeader(BuildContext context, TrackingState state) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final active = state.status == TrackingStatus.active;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BrutalPill(
                text: active
                    ? context.l10n.trackingRunning
                    : state.autoPaused
                        ? context.l10n.trackingAutoPaused
                        : context.l10n.trackingPaused,
                color: active ? c.go : c.pause,
                icon: active ? Icons.circle : Icons.pause_rounded,
              ),
              const SizedBox(height: 8),
              Text(
                state.formattedDuration,
                style: text.displayLarge?.copyWith(fontSize: 48, fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ],
          ),
        ),
        // Silence (or bring back) the voice without leaving the run.
        IconButton(
          tooltip: ref.watch(spokenUpdatesProvider) ? context.l10n.trackingVoiceMute : context.l10n.trackingVoiceUnmute,
          icon: Icon(
            ref.watch(spokenUpdatesProvider) ? Icons.volume_up_rounded : Icons.volume_off_rounded,
            color: c.ink,
          ),
          onPressed: () {
            HapticFeedback.selectionClick();
            final notifier = ref.read(spokenUpdatesProvider.notifier);
            notifier.set(!ref.read(spokenUpdatesProvider));
          },
        ),
        Moop(size: 64, running: active, mood: active ? MoopMood.idle : MoopMood.sleepy),
      ],
    );
  }

  // ------------------------------------------------------------------- map

  Widget _buildMapCard(BuildContext context, TrackingState state) {
    final c = context.stride;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final mapStyle = dark ? 'dataviz-dark' : 'dataviz';
    final here = state.currentLocation;

    return BrutalCard(
      padding: EdgeInsets.zero,
      color: c.surfaceAlt,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Brutal.radius - Brutal.outline),
        child: Stack(
          children: [
            AnimatedOpacity(
              duration: const Duration(milliseconds: 600),
              opacity: _isMapReady ? 1 : 0,
              child: FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: here ?? const LatLng(0, 0),
                  initialZoom: _idleZoom,
                  onMapReady: () {
                    if (mounted) setState(() => _isMapReady = true);
                  },
                ),
                children: [
                  TileLayer(
                    urlTemplate:
                        'https://api.maptiler.com/maps/$mapStyle/{z}/{x}/{y}.png?key=${Secrets.mapTilerKey}',
                    userAgentPackageName: 'in.moops.stride',
                  ),
                  if (state.routePoints.length > 1)
                    PolylineLayer(polylines: [
                      // One line per stretch: nothing drawn across a pause.
                      for (final color in [c.outline, c.go])
                        for (final stretch in routeStretches(state.routePoints, state.routeBreaks))
                          Polyline(
                            points: stretch,
                            color: color,
                            strokeWidth: color == c.go ? 5 : 9,
                            strokeCap: StrokeCap.round,
                            strokeJoin: StrokeJoin.round,
                          ),
                    ]),
                  if (here != null)
                    MarkerLayer(markers: [
                      Marker(
                        point: here,
                        width: 26,
                        height: 26,
                        child: Container(
                          decoration: BoxDecoration(
                            color: c.coral,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.outline, width: Brutal.outline),
                          ),
                        ),
                      ),
                    ]),
                  const RichAttributionWidget(attributions: mapAttributions),
                ],
              ),
            ),
            if (here == null)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Moop(size: 72, mood: MoopMood.sleepy),
                    const SizedBox(height: 8),
                    Text(context.l10n.trackingFindingYou, style: Theme.of(context).textTheme.bodyMedium),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------- info blocks

  Widget _buildHomeBlocks(BuildContext context) {
    final c = context.stride;
    final progress = ref.watch(progressProvider);
    void openProgress() => Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const ProgressScreen()))
        .then((_) => ref.read(progressProvider.notifier).refresh());

    return Row(
      children: [
        Expanded(
          child: _InfoBlock(
            color: c.butter,
            icon: Icons.local_fire_department_rounded,
            value: '${progress.currentStreak}',
            label: context.l10n.trackingStreakLabel(progress.currentStreak),
            onTap: openProgress,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(child: _buildWeekBlock(context, progress)),
      ],
    );
  }

  /// This week's distance; with a goal, progress towards it as a ring.
  /// Opens the goal picker.
  Widget _buildWeekBlock(BuildContext context, ProgressState progress) {
    final c = context.stride;
    final l10n = context.l10n;
    final isKm = ref.watch(isKmProvider);
    final goal = ref.watch(profileProvider).value?.weeklyGoalMeters;
    void openGoal() => showWeeklyGoalSheet(context);

    if (goal == null) {
      return _InfoBlock(
        color: c.sky,
        icon: Icons.calendar_today_rounded,
        value: _weekDistance(context, progress),
        label: l10n.goalTileSet,
        onTap: openGoal,
      );
    }

    final now = DateTime.now();
    final p = GoalProgress(goalMeters: goal, doneMeters: progress.weekDistanceMeters);
    _celebrateMilestone(p, now);
    return Stack(
      children: [
        _InfoBlock(
          color: p.hit ? c.sage : c.sky,
          icon: p.hit ? Icons.emoji_events_rounded : Icons.calendar_today_rounded,
          value:
              '${goalValueText(context, p.doneMeters, isKm: isKm)}/${goalValueText(context, goal, isKm: isKm)}',
          unit: isKm ? 'km' : 'mi',
          label: p.hit ? l10n.goalTileHit(p.percent) : l10n.goalTileProgress(p.percent),
          onTap: openGoal,
        ),
        Positioned(
          top: 10,
          right: 10,
          child: IgnorePointer(
            child: _GoalRing(fraction: p.fraction, color: p.hit ? c.go : c.butter, track: c.outline),
          ),
        ),
      ],
    );
  }

  /// Moop hops at half the weekly goal and cheers when it's hit, once per
  /// week and goal (remembered on the device).
  void _celebrateMilestone(GoalProgress p, DateTime now) {
    if (_milestonePending) return;
    final prefs = ref.read(sharedPreferencesProvider);
    final due = milestoneToCelebrate(p, now, prefs.getString(_milestoneKey));
    if (due == null) return;
    _milestonePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _milestonePending = false;
      if (!mounted) return;
      prefs.setString(_milestoneKey, seenMilestone(now, p.goalMeters, due));
      setState(() {
        _moopReaction = due == 2 ? MoopReaction.cheer : MoopReaction.hop;
        _moopTick++;
      });
    });
  }

  Widget _buildRunStats(BuildContext context, TrackingState state) {
    final c = context.stride;
    final isKm = ref.watch(isKmProvider);
    final speedMode = ref.watch(speedDisplayProvider);
    final distance = state.distanceKm * (isKm ? 1 : 1 / kmPerMile);
    final l10n = context.l10n;
    return SizedBox(
      height: 140,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 5,
            child: _InfoBlock(
              color: c.sky,
              value: context.fixed(distance, 2),
              label: isKm ? l10n.trackingKilometres : l10n.trackingMiles,
              big: true,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _InfoBlock(
                    color: c.blush,
                    value: formatSpeedOrPace(state.currentSpeed,
                        isKm: isKm, mode: speedMode, decimalSeparator: context.decimalSeparator),
                    // Unit beside the number keeps the label short in every language.
                    unit: speedUnit(speedMode, isKm: isKm),
                    label: speedMode == SpeedDisplay.speed ? l10n.trackingSpeedLabel : l10n.trackingPaceLabel,
                    compact: true,
                  ),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: _InfoBlock(
                    color: c.sage,
                    value: '${state.currentSteps}',
                    label: l10n.trackingSteps,
                    compact: true,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------- controls

  /// Idle: START. Running: only PAUSE, so nothing destructive is one tap
  /// away. Paused: hold-to-finish next to RESUME. Auto-paused: hold-to-finish
  /// next to PAUSE, which makes the pause the user's own; moving resumes.
  Widget _buildControls(BuildContext context, TrackingState state) {
    final c = context.stride;
    final notifier = ref.read(trackingProvider.notifier);
    final l10n = context.l10n;

    switch (state.status) {
      case TrackingStatus.active:
        return _BigButton(
          label: l10n.trackingPause,
          icon: Icons.pause_rounded,
          color: c.pause,
          onTap: () {
            HapticFeedback.lightImpact();
            notifier.pauseTracking();
          },
        );
      case TrackingStatus.paused:
        final finish = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            HoldToConfirmButton(
              icon: Icons.stop_rounded,
              color: c.stop,
              iconColor: textOn(c.stop),
              size: 62,
              onConfirmed: _finishRun,
            ),
            const SizedBox(height: 4),
            // Fixed width so a long translation wraps under the button
            // instead of squeezing the resume button.
            SizedBox(
              width: 92,
              child: Text(
                l10n.trackingHoldToFinish,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
          ],
        );
        if (state.autoPaused) {
          return Row(
            children: [
              finish,
              const SizedBox(width: 14),
              Expanded(
                child: _BigButton(
                  label: l10n.trackingPause,
                  icon: Icons.pause_rounded,
                  color: c.pause,
                  onTap: () {
                    HapticFeedback.lightImpact();
                    notifier.pauseTracking();
                  },
                ),
              ),
            ],
          );
        }
        return Row(
          children: [
            finish,
            const SizedBox(width: 14),
            Expanded(
              child: _BigButton(
                label: l10n.trackingResume,
                icon: Icons.play_arrow_rounded,
                color: c.go,
                onTap: () async {
                  HapticFeedback.lightImpact();
                  final ok = await notifier.resumeTracking();
                  if (!ok && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(l10n.trackingResumeDenied),
                    ));
                  }
                },
              ),
            ),
          ],
        );
      default:
        // Moop sits on the start button's right end, feet on its top edge:
        // waves hello now and then, cheers when the run is started. It
        // ignores touches so taps reach the button and map underneath.
        return Stack(
          clipBehavior: Clip.none,
          children: [
            _BigButton(
              label: l10n.trackingStart,
              icon: Icons.directions_run_rounded,
              color: c.go,
              onTap: () async {
                setState(() {
                  _moopReaction = MoopReaction.cheer;
                  _moopTick++;
                });
                final ok = await notifier.startTracking();
                if (ok) {
                  HapticFeedback.mediumImpact();
                } else if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(l10n.trackingStartDenied),
                  ));
                }
              },
            ),
            Positioned(
              right: 26,
              top: -46,
              child: IgnorePointer(
                child: Moop(
                  size: 56,
                  greet: true,
                  idleWave: const Duration(seconds: 8),
                  reaction: _moopReaction,
                  reactionTick: _moopTick,
                  growth: ref.watch(rewardsProvider).moopGrowth,
                ),
              ),
            ),
          ],
        );
    }
  }

  // ---------------------------------------------------------------- helpers

  String _weekDistance(BuildContext context, ProgressState progress) {
    final isKm = ref.watch(isKmProvider);
    final d = progress.weekDistanceMeters / (isKm ? 1000 : kmPerMile * 1000);
    return '${context.fixed(d, 1)} ${isKm ? 'km' : 'mi'}';
  }

  String _greeting(AppLocalizations l10n) {
    final hour = DateTime.now().hour;
    if (hour < 12) return l10n.trackingGoodMorning;
    if (hour < 17) return l10n.trackingGoodAfternoon;
    return l10n.trackingGoodEvening;
  }
}

/// Level and badge count; opens the badges screen.
class _LevelChip extends StatelessWidget {
  final RewardsSnapshot rewards;
  const _LevelChip({required this.rewards});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    return BrutalCard(
      shadow: 3,
      borderRadius: Brutal.radiusPill,
      color: c.butter,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BadgesScreen())),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.military_tech_rounded, size: 16, color: c.onPastel),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              context.l10n.trackingLevelChip(rewards.level, rewards.earned.length, BadgeId.values.length),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(color: c.onPastel),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.chevron_right_rounded, size: 16, color: c.onPastel),
        ],
      ),
    );
  }
}

/// Progress towards the weekly goal as an outlined ring, full when hit.
class _GoalRing extends StatelessWidget {
  final double fraction;
  final Color color;
  final Color track;
  const _GoalRing({required this.fraction, required this.color, required this.track});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 26,
      height: 26,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: fraction),
        duration: MediaQuery.of(context).disableAnimations ? Duration.zero : const Duration(milliseconds: 700),
        curve: Curves.easeOutCubic,
        builder: (context, value, _) => CustomPaint(painter: _RingPainter(value, color, track)),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double fraction;
  final Color color;
  final Color track;
  _RingPainter(this.fraction, this.color, this.track);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(3.5);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.5
      ..color = track;
    canvas.drawArc(rect, 0, 2 * math.pi, false, base);
    if (fraction > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        2 * math.pi * fraction,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5
          ..strokeCap = StrokeCap.round
          ..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.fraction != fraction || old.color != color || old.track != track;
}

/// A pastel stat block: big value, small mono label.
class _InfoBlock extends StatelessWidget {
  final Color color;
  final IconData? icon;
  final String value;
  /// Shown small after [value], e.g. km/h.
  final String? unit;
  final String label;
  final bool big;
  final bool compact;
  final VoidCallback? onTap;

  const _InfoBlock({
    required this.color,
    required this.value,
    required this.label,
    this.unit,
    this.icon,
    this.big = false,
    this.compact = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final valueSize = big ? 46.0 : (compact ? 22.0 : 30.0);
    return BrutalCard(
      color: color,
      onTap: onTap,
      // Big and compact blocks fill the space their parent row gives them.
      height: big || compact ? double.infinity : null,
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: compact ? 8 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: big || compact ? MainAxisAlignment.spaceBetween : MainAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 20, color: textOn(color)),
            const SizedBox(height: 6),
          ],
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: value),
                if (unit != null)
                  TextSpan(
                    text: ' $unit',
                    style: text.displayLarge?.copyWith(color: textOn(color), fontSize: valueSize * 0.5),
                  ),
              ]),
              style: text.displayLarge?.copyWith(
                fontSize: valueSize,
                color: textOn(color),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 4),
          // Home tiles have room for a second line; the small live-run tiles don't.
          Text(label, style: text.labelSmall?.copyWith(color: textOn(color)), maxLines: compact ? 1 : 2, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

/// The main action: tall, full-width, unmistakable.
class _BigButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _BigButton({required this.label, required this.icon, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return BrutalCard(
      color: color,
      height: 72,
      borderRadius: 36,
      onTap: onTap,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 30, color: textOn(color)),
          const SizedBox(width: 10),
          Text(
            label,
            style: Theme.of(context).textTheme.headlineMedium?.copyWith(color: textOn(color)),
          ),
        ],
      ),
    );
  }
}
