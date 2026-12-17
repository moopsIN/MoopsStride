import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/features/tracking/domain/run_breakdown.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';

/// Zone names, shared by the breakdown and anything else that shows zones.
String zoneLabel(AppLocalizations l10n, EffortZone zone) => switch (zone) {
      EffortZone.walk => l10n.zoneWalk,
      EffortZone.jog => l10n.zoneJog,
      EffortZone.run => l10n.zoneRun,
      EffortZone.fast => l10n.zoneFast,
    };

Color zoneColor(StrideColors c, EffortZone zone) => switch (zone) {
      EffortZone.walk => c.sage,
      EffortZone.jog => c.sky,
      EffortZone.run => c.butter,
      EffortZone.fast => c.blush,
    };

/// "45 s", "8 min" or "1 h 5 min".
String zoneDuration(AppLocalizations l10n, int seconds) {
  if (seconds < 60) return l10n.breakdownSeconds(seconds);
  final minutes = (seconds / 60).round();
  if (minutes < 60) return l10n.breakdownMinutes(minutes);
  return l10n.breakdownHoursMinutes(minutes ~/ 60, minutes % 60);
}

/// The run summary's breakdown: a one-line verdict for short runs, else the
/// speed chart with highlights and, when there's enough to say, effort zones.
/// Shows nothing for an older run too short for a split chart.
class RunBreakdownView extends ConsumerStatefulWidget {
  final ActivityModel activity;
  const RunBreakdownView({super.key, required this.activity});

  @override
  ConsumerState<RunBreakdownView> createState() => _RunBreakdownViewState();
}

class _RunBreakdownViewState extends ConsumerState<RunBreakdownView> {
  late RunBreakdown _breakdown = RunBreakdown.of(widget.activity);

  @override
  void didUpdateWidget(RunBreakdownView old) {
    super.didUpdateWidget(old);
    if (old.activity != widget.activity) _breakdown = RunBreakdown.of(widget.activity);
  }

  @override
  Widget build(BuildContext context) {
    final b = _breakdown;
    if (!b.isShort && !b.hasChart) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.l10n.breakdownTitle, style: text.labelSmall),
        const SizedBox(height: 8),
        if (b.isShort)
          _ShortRunLine(zone: b.overallZone)
        else ...[
          _SpeedCard(breakdown: b),
          if (b.zones.isNotEmpty) ...[
            const SizedBox(height: 10),
            _ZonesCard(zones: b.zones),
          ],
        ],
      ],
    );
  }
}

class _ShortRunLine extends StatelessWidget {
  final EffortZone zone;
  const _ShortRunLine({required this.zone});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final line = switch (zone) {
      EffortZone.walk => l10n.breakdownShortWalk,
      EffortZone.jog => l10n.breakdownShortJog,
      EffortZone.run => l10n.breakdownShortRun,
      EffortZone.fast => l10n.breakdownShortFast,
    };
    final color = zoneColor(context.stride, zone);
    return BrutalCard(
      color: color,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Row(
        children: [
          const Moop(size: 40, mood: MoopMood.happy, animate: false),
          const SizedBox(width: 12),
          Expanded(
            child: Text(line, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: textOn(color))),
          ),
        ],
      ),
    );
  }
}

class _SpeedCard extends ConsumerWidget {
  final RunBreakdown breakdown;
  const _SpeedCard({required this.breakdown});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final mode = ref.watch(speedDisplayProvider);
    final b = breakdown;
    final perSplit = b.chart == BreakdownChart.perSplit;
    final unitName = b.splitUnitMeters > 1001 ? 'mi' : 'km';
    // Pace and speed in the unit the run's splits were recorded in, so a
    // mile chart reads in miles even if the setting changed since.
    final isKm = perSplit ? unitName == 'km' : ref.watch(isKmProvider);
    final unitUpper = unitName.toUpperCase();

    String value(double kmh) =>
        '${formatSpeedOrPace(kmh, isKm: isKm, mode: mode, decimalSeparator: context.decimalSeparator)} ${speedUnit(mode, isKm: isKm)}';
    String barName(SpeedBar bar) =>
        perSplit ? l10n.breakdownSplitNumber(unitName, bar.number) : l10n.breakdownMinuteNumber(bar.number);

    final heading = switch ((perSplit, mode)) {
      (true, SpeedDisplay.speed) => l10n.breakdownSpeedPerSplit(unitUpper),
      (true, SpeedDisplay.pace) => l10n.breakdownPacePerSplit(unitUpper),
      (false, SpeedDisplay.speed) => l10n.breakdownSpeedPerMinute,
      (false, SpeedDisplay.pace) => l10n.breakdownPacePerMinute,
    };
    final h = b.highlights;

    return BrutalCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(heading, style: text.labelSmall),
          const SizedBox(height: 10),
          SizedBox(
            height: 150,
            child: CustomPaint(
              painter: _SpeedChartPainter(
                bars: b.bars,
                line: b.line,
                fastest: h?.fastest,
                barColor: c.go,
                fastestColor: c.butter,
                lineColor: c.coral,
                outline: c.outline,
                labelStyle: text.labelSmall!.copyWith(color: c.inkMuted, fontSize: 10),
                textDirection: Directionality.of(context),
              ),
            ),
          ),
          if (h != null) ...[
            const SizedBox(height: 12),
            _HighlightRow(
              label: perSplit ? l10n.breakdownFastestSplit(unitUpper) : l10n.breakdownFastestMinute,
              value: '${barName(h.fastest)} · ${value(h.fastest.speedKmH)}',
              color: c.butter,
            ),
            const SizedBox(height: 6),
            _HighlightRow(
              label: perSplit ? l10n.breakdownSlowestSplit(unitUpper) : l10n.breakdownSlowestMinute,
              value: '${barName(h.slowest)} · ${value(h.slowest.speedKmH)}',
              color: c.sky,
            ),
            const SizedBox(height: 6),
            _HighlightRow(
              label: l10n.breakdownEvenness,
              value: switch (h.evenness) {
                Evenness.steady => l10n.breakdownEvennessSteady,
                Evenness.fairlySteady => l10n.breakdownEvennessFairlySteady,
                Evenness.varied => l10n.breakdownEvennessVaried,
              },
              color: c.sage,
            ),
          ],
        ],
      ),
    );
  }
}

class _HighlightRow extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _HighlightRow({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    return Row(
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: c.outline, width: 2),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(label, style: text.labelSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            style: text.bodyMedium?.copyWith(color: c.ink),
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

class _ZonesCard extends StatelessWidget {
  final List<ZoneTotal> zones;
  const _ZonesCard({required this.zones});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final totalSeconds = zones.fold<int>(0, (s, z) => s + z.seconds);

    return BrutalCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.breakdownZones, style: text.labelSmall),
          const SizedBox(height: 10),
          // Time in each zone as one outlined bar.
          Container(
            height: 22,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.outline, width: 2),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Row(
                children: [
                  for (final (i, z) in zones.indexed)
                    Expanded(
                      flex: math.max(1, (z.seconds * 1000 / math.max(1, totalSeconds)).round()),
                      child: Container(
                        decoration: BoxDecoration(
                          color: zoneColor(c, z.zone),
                          border: i == 0 ? null : Border(left: BorderSide(color: c.outline, width: 2)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          for (final z in zones.reversed) ...[
            Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: zoneColor(c, z.zone),
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(color: c.outline, width: 2),
                  ),
                ),
                const SizedBox(width: 8),
                Text(zoneLabel(l10n, z.zone), style: text.titleSmall),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.breakdownZoneDetail(
                      zoneDuration(l10n, z.seconds),
                      '${(z.timeShare * 100).round()}',
                      z.kcal.toStringAsFixed(0),
                    ),
                    style: text.bodyMedium,
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          const SizedBox(height: 2),
          Text(l10n.breakdownCaloriesEstimated, style: text.bodySmall?.copyWith(color: c.inkMuted)),
        ],
      ),
    );
  }
}

/// Outlined bars (taller is faster, whichever of speed or pace is shown),
/// the fastest in [fastestColor], partial ones faded, and an optional
/// smoothed speed line on top.
class _SpeedChartPainter extends CustomPainter {
  final List<SpeedBar> bars;
  final List<SpeedPoint> line;
  final SpeedBar? fastest;
  final Color barColor;
  final Color fastestColor;
  final Color lineColor;
  final Color outline;
  final TextStyle labelStyle;
  final TextDirection textDirection;

  _SpeedChartPainter({
    required this.bars,
    required this.line,
    required this.fastest,
    required this.barColor,
    required this.fastestColor,
    required this.lineColor,
    required this.outline,
    required this.labelStyle,
    required this.textDirection,
  });

  static const double _labelHeight = 16;

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) return;
    final chartHeight = size.height - _labelHeight;
    final speeds = [...bars.map((b) => b.speedKmH), ...line.map((p) => p.speedKmH)];
    final top = speeds.reduce(math.max) * 1.08;
    final low = speeds.reduce(math.min);
    // Start the axis below the slowest bar, so differences are visible
    // without exaggerating them.
    final floor = math.max(0.0, low - math.max(1.0, (top - low) * 0.6));
    double y(double kmh) => chartHeight - (kmh - floor) / math.max(0.1, top - floor) * chartHeight;

    final slot = size.width / bars.length;
    final barWidth = math.min(28.0, slot * 0.7);
    final fill = Paint();
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = outline;
    final labelEvery = (bars.length / 10).ceil();

    for (final (i, bar) in bars.indexed) {
      final cx = slot * (i + 0.5);
      final rect = RRect.fromRectAndCorners(
        Rect.fromLTRB(cx - barWidth / 2, y(bar.speedKmH).clamp(0, chartHeight - 2), cx + barWidth / 2, chartHeight),
        topLeft: const Radius.circular(5),
        topRight: const Radius.circular(5),
      );
      final color = identical(bar, fastest) ? fastestColor : barColor;
      fill.color = bar.partial ? color.withValues(alpha: 0.45) : color;
      canvas.drawRRect(rect, fill);
      canvas.drawRRect(rect, stroke);
      if (i % labelEvery == 0 || i == bars.length - 1) {
        _label(canvas, '${bar.number}', Offset(cx, chartHeight + 2));
      }
    }

    if (line.length > 1) {
      final path = Path();
      for (final (i, p) in line.indexed) {
        // x is in split units; bars sit one per slot from 0.
        final offset = Offset((p.x * slot).clamp(0, size.width), y(p.speedKmH).clamp(0, chartHeight));
        i == 0 ? path.moveTo(offset.dx, offset.dy) : path.lineTo(offset.dx, offset.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.5
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..color = outline,
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..color = lineColor,
      );
    }
  }

  void _label(Canvas canvas, String text, Offset topCenter) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: labelStyle),
      textDirection: textDirection,
    )..layout();
    painter.paint(canvas, topCenter - Offset(painter.width / 2, 0));
  }

  @override
  bool shouldRepaint(_SpeedChartPainter old) =>
      old.bars != bars ||
      old.line != line ||
      old.barColor != barColor ||
      old.fastestColor != fastestColor ||
      old.lineColor != lineColor ||
      old.outline != outline ||
      old.labelStyle != labelStyle;
}
