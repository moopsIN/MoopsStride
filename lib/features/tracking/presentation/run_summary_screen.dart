import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:stride/features/rewards/presentation/celebration_sheet.dart';
import 'package:stride/features/rewards/domain/unlocks.dart';
import 'package:stride/features/rewards/providers/rewards_provider.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:stride/core/config/secrets.dart';
import 'package:stride/core/widgets/map_attribution.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/features/progress/providers/progress_provider.dart';
import 'package:stride/features/gpx/data/gpx_files.dart';
import 'package:stride/features/review/review_prompt.dart';
import 'package:stride/features/tracking/domain/run_breakdown.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/presentation/run_breakdown_view.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';

/// A finished run as a shareable card: a large framed route map, headline
/// distance and pastel stat tiles.
class RunSummaryScreen extends ConsumerStatefulWidget {
  final ActivityModel activity;
  /// What this run unlocked; celebrated once when the summary opens.
  final Unlocks unlocks;

  /// Opened straight after finishing and saving this run (not from
  /// history), and the run went smoothly: a happy moment that may ask for
  /// a Play Store review.
  final bool mayAskForReview;

  const RunSummaryScreen({super.key, required this.activity, this.unlocks = Unlocks.none, this.mayAskForReview = false});

  @override
  ConsumerState<RunSummaryScreen> createState() => _RunSummaryScreenState();
}

class _RunSummaryScreenState extends ConsumerState<RunSummaryScreen> {
  final GlobalKey _shareKey = GlobalKey();
  bool _isSharing = false;
  /// True while the share image is rendered, so buttons stay out of it.
  bool _isCapturing = false;

  ActivityModel get activity => widget.activity;

  @override
  void initState() {
    super.initState();
    if (!widget.unlocks.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await showCelebration(context, widget.unlocks);
        // Right after a celebration closes is the happiest moment to ask.
        if (mounted && widget.mayAskForReview) _maybeAskForReview(ReviewMoment.celebrationClosed);
      });
    } else if (widget.mayAskForReview) {
      // Give the summary a moment on screen before anything else appears.
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) _maybeAskForReview(ReviewMoment.runSaved);
      });
    }
  }

  void _maybeAskForReview(ReviewMoment moment) {
    ref.read(reviewPrompterProvider).maybeAsk(moment, runKept: !TrackingNotifier.isTooShort(activity));
  }

  Future<void> _exportGpx() async {
    try {
      await ref.read(gpxFilesProvider).share(activity, text: context.l10n.gpxShareText);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.gpxExportFailed)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    return Scaffold(
      body: NotebookBackground(
        seed: 5,
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RepaintBoundary(
                        key: _shareKey,
                        child: Container(
                          // Solid ground so the shared image isn't transparent.
                          color: c.background,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildMapCard(context),
                              const SizedBox(height: 18),
                              _buildHeadline(context)
                                  .animate()
                                  .fadeIn(duration: 350.ms)
                                  .slideY(begin: 0.15, curve: Curves.easeOut),
                              const SizedBox(height: 16),
                              _buildStatsGrid(context),
                              if (_isCapturing) ...[
                                const SizedBox(height: 14),
                                Text(context.l10n.summaryShareFooter,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context).textTheme.labelSmall),
                              ],
                            ],
                          ),
                        ),
                      ),
                      // Outside the share image, which stays a compact card.
                      const SizedBox(height: 22),
                      RunBreakdownView(activity: activity),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 16, 12),
                child: _buildActions(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------- map

  Widget _buildMapCard(BuildContext context) {
    final c = context.stride;
    final points = activity.routePoints;
    return BrutalCard(
      height: 340,
      padding: EdgeInsets.zero,
      color: c.surfaceAlt,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Brutal.radius - Brutal.outline),
        child: Stack(
          children: [
            Positioned.fill(
              child: points.isEmpty ? _buildNoRoute(context) : _buildMap(context),
            ),
            if (!_isCapturing)
              Positioned(
                top: 10,
                left: 10,
                right: 10,
                child: Row(
                  children: [
                    _CircleButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
                    const Spacer(),
                    _isSharing
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                          )
                        : _CircleButton(icon: Icons.ios_share_rounded, onTap: _shareRun),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMap(BuildContext context) {
    final c = context.stride;
    final points = activity.routePoints;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return FlutterMap(
      options: MapOptions(
        initialCameraFit: points.length > 1
            ? CameraFit.bounds(
                bounds: LatLngBounds.fromPoints(points),
                padding: const EdgeInsets.fromLTRB(40, 64, 40, 32),
              )
            : null,
        initialCenter: points.first,
        initialZoom: 15,
        interactionOptions: const InteractionOptions(
          flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
        ),
      ),
      children: [
        TileLayer(
          urlTemplate:
              'https://api.maptiler.com/maps/${dark ? 'dataviz-dark' : 'dataviz'}/{z}/{x}/{y}.png?key=${Secrets.mapTilerKey}',
          userAgentPackageName: 'in.moops.stride',
        ),
        PolylineLayer(polylines: [
          // One line per stretch: nothing drawn across a pause.
          for (final color in [c.outline, c.go])
            for (final stretch in routeStretches(points, activity.samples?.routeBreaks ?? const []))
              Polyline(
                points: stretch,
                color: color,
                strokeWidth: color == c.go ? 5 : 9,
                strokeCap: StrokeCap.round,
                strokeJoin: StrokeJoin.round,
              ),
        ]),
        MarkerLayer(markers: [
          Marker(point: points.first, width: 22, height: 22, child: _RouteDot(color: c.go)),
          Marker(point: points.last, width: 22, height: 22, child: _RouteDot(color: c.coral)),
        ]),
        const RichAttributionWidget(attributions: mapAttributions),
      ],
    );
  }

  Widget _buildNoRoute(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Moop(size: 64, mood: MoopMood.sleepy, animate: false),
          const SizedBox(height: 8),
          Text(context.l10n.summaryNoRoute, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ),
    );
  }

  // -------------------------------------------------------------- headline

  Widget _buildHeadline(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final isKm = ref.watch(isKmProvider);
    final distance = activity.distanceMeters / (isKm ? 1000 : kmPerMile * 1000);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${activity.type == 'walk' ? context.l10n.summaryTypeWalk : context.l10n.summaryTypeRun} · ${_formatDate(context, activity.startTime)}',
                style: text.labelSmall,
              ),
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        context.fixed(distance, 2),
                        style: text.displayLarge?.copyWith(fontSize: 64, height: 1),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  BrutalPill(text: isKm ? 'KM' : 'MI', color: c.butter),
                ],
              ),
            ],
          ),
        ),
        Moop(size: 76, mood: MoopMood.excited, growth: ref.watch(rewardsProvider).moopGrowth),
      ],
    );
  }

  // ----------------------------------------------------------------- stats

  Widget _buildStatsGrid(BuildContext context) {
    final c = context.stride;
    final isKm = ref.watch(isKmProvider);
    final speedMode = ref.watch(speedDisplayProvider);
    final l10n = context.l10n;
    Widget row(Widget a, Widget b) => Row(
          children: [Expanded(child: a), const SizedBox(width: 6), Expanded(child: b)],
        );
    // Cadence and elevation only when the run has them.
    final cadence = Cadence.of(activity);
    final gain = activity.elevationGainMeters;
    final extras = <Widget>[
      if (cadence != null)
        _StatTile(
          color: c.surface,
          icon: Icons.graphic_eq_rounded,
          label: l10n.summaryCadence,
          unit: l10n.summaryCadenceUnit,
          value: cadence.approximate
              ? l10n.summaryCadenceApprox('${cadence.stepsPerMinute}')
              : '${cadence.stepsPerMinute}',
        ),
      if (gain != null)
        _StatTile(
          color: c.surface,
          icon: Icons.terrain_rounded,
          label: l10n.summaryElevation,
          unit: isKm ? 'm' : 'ft',
          value: (isKm ? gain : gain * 3.28084).toStringAsFixed(0),
        ),
    ];
    return Column(
      children: [
        row(
          _StatTile(color: c.butter, icon: Icons.schedule_rounded, label: l10n.summaryTime, value: formatDuration(activity.durationSeconds)),
          _StatTile(
            color: c.blush,
            icon: Icons.speed_rounded,
            label: speedMode == SpeedDisplay.speed ? l10n.summaryAvgSpeed : l10n.summaryAvgPace,
            unit: speedUnit(speedMode, isKm: isKm),
            value: formatSpeedOrPace(activity.avgSpeedKmH,
                isKm: isKm, mode: speedMode, decimalSeparator: context.decimalSeparator),
          ),
        ),
        const SizedBox(height: 6),
        row(
          _StatTile(
            color: c.sky,
            icon: Icons.local_fire_department_rounded,
            label: l10n.summaryCalories,
            value: activity.caloriesEstimate.toStringAsFixed(0),
          ),
          _StatTile(color: c.sage, icon: Icons.directions_walk_rounded, label: l10n.summarySteps, value: '${activity.steps}'),
        ),
        if (extras.isNotEmpty) ...[
          const SizedBox(height: 6),
          extras.length == 2 ? row(extras[0], extras[1]) : extras.single,
        ],
      ].animate(interval: 60.ms).fadeIn(duration: 300.ms).slideY(begin: 0.2, curve: Curves.easeOut),
    );
  }

  // --------------------------------------------------------------- actions

  Widget _buildActions(BuildContext context) {
    final c = context.stride;
    return Row(
      children: [
        BrutalCard(
          width: 58,
          height: 58,
          borderRadius: Brutal.radiusSmall,
          color: c.surface,
          onTap: () => _deleteWithUndo(context),
          child: Icon(Icons.delete_outline_rounded, color: c.ink, size: 26),
        ),
        const SizedBox(width: 8),
        if (activity.routePoints.length >= 2) ...[
          Tooltip(
            message: context.l10n.gpxExport,
            child: BrutalCard(
              width: 58,
              height: 58,
              borderRadius: Brutal.radiusSmall,
              color: c.surface,
              onTap: _exportGpx,
              child: Icon(Icons.route_rounded, color: c.ink, size: 26, semanticLabel: context.l10n.gpxExport),
            ),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: BrutalCard(
            height: 58,
            borderRadius: Brutal.radiusSmall,
            color: c.brand,
            onTap: () => Navigator.of(context).popUntil((route) => route.isFirst),
            child: Center(
              child: Text(
                context.l10n.summaryDone,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: c.onBrand),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _shareRun() async {
    if (_isSharing || _isCapturing) return;
    setState(() => _isCapturing = true);

    try {
      // Let the frame without buttons (and with the footer) paint first.
      await Future.delayed(const Duration(milliseconds: 100));
      final boundary = _shareKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;

      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final pngBytes = byteData?.buffer.asUint8List();

      if (mounted) {
        setState(() {
          _isCapturing = false;
          _isSharing = true;
        });
      }
      if (pngBytes == null) return;

      final tempDir = await getTemporaryDirectory();
      final file = File('${tempDir.path}/stride_run_summary.png');
      await file.writeAsBytes(pngBytes);

      if (!mounted) return;
      final shareText = context.l10n.summaryShareText;
      // ignore: deprecated_member_use
      await Share.shareXFiles([XFile(file.path)], text: shareText);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.summaryShareFailed)));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isCapturing = false;
          _isSharing = false;
        });
      }
    }
  }

  /// Deletes straight away and offers Undo, instead of a confirm dialog.
  /// The delete only syncs once the snackbar closes without Undo.
  Future<void> _deleteWithUndo(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final progress = ref.read(progressProvider.notifier);
    final id = activity.id;
    final l10n = context.l10n;

    await progress.deleteActivity(id);
    if (!context.mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);

    messenger.clearSnackBars();
    messenger
        .showSnackBar(SnackBar(
          content: Text(l10n.summaryRunDeleted),
          duration: const Duration(seconds: 5),
          action: SnackBarAction(
            label: l10n.summaryUndo,
            onPressed: () async {
              if (!await progress.undoDelete(id)) {
                messenger.showSnackBar(SnackBar(content: Text(l10n.summaryRestoreFailed)));
              }
            },
          ),
        ))
        .closed
        .then((reason) {
      if (reason != SnackBarClosedReason.action) progress.commitDeletes();
    });
  }

  /// e.g. "DEC 17, 2026 · 6:05 PM" or "17 DIC 2026 · 18:05".
  String _formatDate(BuildContext context, DateTime dt) =>
      '${context.mediumDate(dt).toUpperCase()} · ${context.clockTime(dt).toUpperCase()}';
}

class _StatTile extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String label;
  final String value;
  /// Shown small after [value] (e.g. km/h), so the label stays short.
  final String? unit;

  const _StatTile({required this.color, required this.icon, required this.label, required this.value, this.unit});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    // Pastels keep dark text in both themes; the plain surface follows it.
    final fg = color == c.surface ? c.ink : c.onPastel;
    return BrutalCard(
      color: color,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Expanded(
                child: Text(label, style: text.labelSmall?.copyWith(color: fg), overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: value),
                if (unit != null)
                  TextSpan(text: ' $unit', style: text.titleMedium?.copyWith(color: fg)),
              ]),
              style: text.displaySmall?.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// Start/finish marker: a filled dot with an ink ring, readable on any tile.
class _RouteDot extends StatelessWidget {
  final Color color;
  const _RouteDot({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: context.stride.outline, width: Brutal.outline),
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _CircleButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    return BrutalCard(
      width: 44,
      height: 44,
      borderRadius: 22,
      shadow: 3,
      color: c.surface,
      onTap: onTap,
      child: Icon(icon, size: 22, color: c.ink),
    );
  }
}
