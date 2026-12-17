import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:stride/features/rewards/presentation/rewards_widgets.dart';
import 'package:stride/features/rewards/presentation/badges_screen.dart';
import 'package:stride/features/rewards/providers/rewards_provider.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/core/widgets/empty_state.dart';
import 'package:stride/core/widgets/screen_header.dart';
import 'package:stride/features/progress/domain/records.dart';
import 'package:stride/features/progress/presentation/record_labels.dart';
import 'package:stride/features/progress/providers/progress_provider.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/presentation/run_summary_screen.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';

class ProgressScreen extends ConsumerWidget {
  const ProgressScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(progressProvider);
    final isKm = ref.watch(isKmProvider);
    final speedMode = ref.watch(speedDisplayProvider);
    final l10n = context.l10n;

    return Scaffold(
      body: NotebookBackground(
        seed: 6,
        child: SafeArea(
          child: Column(
            children: [
              ScreenHeader(title: l10n.progressTitle),
              Expanded(
                child: state.isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : state.activities.isEmpty
                        ? EmptyState(
                            title: l10n.progressEmptyTitle,
                            subtitle: l10n.progressEmptySubtitle,
                          )
                        : _Body(state: state, isKm: isKm, speedMode: speedMode),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  final ProgressState state;
  final bool isKm;
  final SpeedDisplay speedMode;

  const _Body({required this.state, required this.isKm, required this.speedMode});

  double get _unit => isKm ? 1000 : kmPerMile * 1000;
  String get _unitLabel => isKm ? 'km' : 'mi';

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final total = state.activities.fold<double>(0, (s, a) => s + a.distanceMeters) / _unit;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 16, 24),
      children: [
        Consumer(
          builder: (context, ref, _) => LevelCard(
            rewards: ref.watch(rewardsProvider),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BadgesScreen())),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: _Metric(color: c.butter, value: context.fixed(total, 1), label: l10n.progressTotalDistance(_unitLabel.toUpperCase()))),
            const SizedBox(width: 6),
            Expanded(child: _Metric(color: c.sky, value: '${state.activities.length}', label: l10n.progressRuns)),
            const SizedBox(width: 6),
            Expanded(child: _Metric(color: c.blush, value: '${state.currentStreak}', label: l10n.progressStreak)),
          ],
        ),
        const SizedBox(height: 22),
        Text(l10n.progressRecords, style: text.labelSmall),
        const SizedBox(height: 8),
        _RecordsCard(records: state.records, isKm: isKm),
        const SizedBox(height: 22),
        Text(l10n.progressRecentRuns(_unitLabel.toUpperCase()), style: text.labelSmall),
        const SizedBox(height: 8),
        BrutalCard(
          height: 190,
          padding: const EdgeInsets.fromLTRB(12, 18, 12, 10),
          child: _RecentChart(activities: state.activities, unitMeters: _unit),
        ),
        const SizedBox(height: 22),
        Text(l10n.progressHistory, style: text.labelSmall),
        const SizedBox(height: 8),
        for (final (i, a) in state.activities.indexed)
          _HistoryRow(activity: a, isKm: isKm, speedMode: speedMode, color: [c.butter, c.sky, c.blush, c.sage][i % 4]),
      ].animate(interval: 30.ms).fadeIn(duration: 250.ms),
    );
  }
}

class _Metric extends StatelessWidget {
  final Color color;
  final String value;
  final String label;

  const _Metric({required this.color, required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final fg = color == c.surface ? c.ink : c.onPastel;
    return BrutalCard(
      color: color,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: text.headlineMedium?.copyWith(color: fg)),
          ),
          const SizedBox(height: 4),
          Text(label, style: text.labelSmall?.copyWith(color: fg), maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

/// Every personal record with the date it was set; unset ones say so.
class _RecordsCard extends StatelessWidget {
  final Records records;
  final bool isKm;

  const _RecordsCard({required this.records, required this.isKm});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    return BrutalCard(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      child: Column(
        children: [
          for (final (i, id) in RecordId.values.indexed) ...[
            if (i > 0) Divider(height: 1, thickness: 1.5, color: c.outline.withValues(alpha: 0.15)),
            _RecordRow(id: id, entry: records[id], isKm: isKm),
          ],
        ],
      ),
    );
  }
}

class _RecordRow extends StatelessWidget {
  final RecordId id;
  final RecordEntry? entry;
  final bool isKm;

  const _RecordRow({required this.id, required this.entry, required this.isKm});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final e = entry;
    final (icon, color) = switch (id) {
      RecordId.longestRun => (Icons.emoji_events_rounded, c.sage),
      RecordId.longestStreak => (Icons.local_fire_department_rounded, c.blush),
      RecordId.biggestWeek => (Icons.calendar_month_rounded, c.sky),
      _ => (Icons.bolt_rounded, c.butter),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: Brutal.box(c, color: color, radius: 10, shadow: 0),
            child: Icon(icon, size: 18, color: c.onPastel),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(recordLabel(l10n, id), style: text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (e != null)
                  Text(
                    id == RecordId.biggestWeek ? l10n.recordWeekOf(context.mediumDate(e.date)) : context.mediumDate(e.date),
                    style: text.bodySmall?.copyWith(color: c.inkMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            e == null ? l10n.recordNotYet : recordValue(context, e, isKm: isKm),
            style: e == null ? text.bodyMedium?.copyWith(color: c.inkMuted) : text.headlineSmall,
          ),
        ],
      ),
    );
  }
}

/// Last seven runs as outlined bars, newest on the right.
class _RecentChart extends StatelessWidget {
  final List<ActivityModel> activities;
  final double unitMeters;

  const _RecentChart({required this.activities, required this.unitMeters});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final recent = (List<ActivityModel>.from(activities)..sort((a, b) => a.startTime.compareTo(b.startTime)))
        .reversed
        .take(7)
        .toList()
        .reversed
        .toList();
    final values = recent.map((a) => a.distanceMeters / unitMeters).toList();
    final maxY = values.fold<double>(0, (m, v) => v > m ? v : m);

    return BarChart(
      BarChartData(
        maxY: maxY == 0 ? 1 : maxY * 1.2,
        alignment: BarChartAlignment.spaceAround,
        gridData: const FlGridData(show: false),
        borderData: FlBorderData(show: false),
        barTouchData: BarTouchData(enabled: false),
        titlesData: FlTitlesData(
          leftTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          topTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 18,
              getTitlesWidget: (v, meta) => Text(context.fixed(values[v.toInt()], 1), style: text.labelSmall),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 20,
              getTitlesWidget: (v, meta) {
                final d = recent[v.toInt()].startTime;
                return Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('${d.day}/${d.month}', style: text.labelSmall),
                );
              },
            ),
          ),
        ),
        barGroups: [
          for (final (i, v) in values.indexed)
            BarChartGroupData(x: i, barRods: [
              BarChartRodData(
                toY: v,
                width: 22,
                color: i == values.length - 1 ? c.butter : c.go,
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(color: c.outline, width: 2),
              ),
            ]),
        ],
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  final ActivityModel activity;
  final bool isKm;
  final SpeedDisplay speedMode;
  final Color color;

  const _HistoryRow({required this.activity, required this.isKm, required this.speedMode, required this.color});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final d = activity.startTime;
    // Abbreviations like "Dez." lose their dot to fit the small date tile.
    final month = context.shortMonth(d).replaceAll('.', '').toUpperCase();
    final distance = activity.distanceMeters / (isKm ? 1000 : kmPerMile * 1000);

    return BrutalCard(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      onTap: () async {
        // The list holds runs without their routes; load the full record.
        final row = await LocalDatabase.instance.getActivity(activity.id);
        if (!context.mounted) return;
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => RunSummaryScreen(activity: row != null ? ActivityModel.fromMap(row) : activity),
        ));
      },
      child: Row(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: Brutal.box(c, color: color, radius: Brutal.radiusSmall, shadow: 0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text('${d.day}', style: text.headlineSmall?.copyWith(color: c.onPastel, height: 1)),
                Text(month, style: text.labelSmall?.copyWith(color: c.onPastel, fontSize: 10)),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${context.fixed(distance, 2)} ${isKm ? 'km' : 'mi'}', style: text.headlineSmall),
                const SizedBox(height: 2),
                Text(
                  '${formatDuration(activity.durationSeconds)} · ${formatSpeedOrPace(activity.avgSpeedKmH, isKm: isKm, mode: speedMode, decimalSeparator: context.decimalSeparator)} ${speedUnit(speedMode, isKm: isKm)}',
                  style: text.bodyMedium,
                ),
              ],
            ),
          ),
          Icon(Icons.arrow_forward_rounded, color: c.ink),
        ],
      ),
    );
  }
}
