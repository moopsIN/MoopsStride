import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/features/progress/domain/recap.dart';
import 'package:stride/features/progress/providers/recap_provider.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/features/rewards/presentation/rewards_widgets.dart';
import 'package:stride/features/tracking/presentation/run_breakdown_view.dart' show zoneDuration;
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';
import 'package:stride/theme/notebook_background.dart';

String _localeTag(BuildContext context) => Localizations.localeOf(context).toString();

/// "your november" or "your 2026 with moop".
String recapTitle(BuildContext context, Recap recap) {
  final l10n = context.l10n;
  final p = recap.period;
  if (p.kind == RecapKind.year) return l10n.recapYearTitle('${p.year}');
  return l10n.recapMonthTitle(DateFormat.MMMM(_localeTag(context)).format(p.start).toLowerCase());
}

String _distance(BuildContext context, double meters, {required bool isKm, int digits = 1}) =>
    context.fixed(meters / (isKm ? 1000 : kmPerMile * 1000), digits);

/// The home screen's invitation to this period's recap, with a dismiss.
class RecapBanner extends ConsumerWidget {
  final Recap recap;
  const RecapBanner({super.key, required this.recap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final isKm = ref.watch(isKmProvider);
    return BrutalCard(
      color: c.butter,
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecapScreen(recap: recap))),
      child: Row(
        children: [
          Moop(size: 34, mood: MoopMood.happy, animate: false, growth: Levels.growthFor(recap.levelAfter)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(recapTitle(context, recap),
                    style: text.titleMedium?.copyWith(color: c.onPastel), maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  l10n.recapBannerSummary(_distance(context, recap.distanceMeters, isKm: isKm), isKm ? 'km' : 'mi', recap.runs),
                  style: text.labelSmall?.copyWith(color: c.onPastel),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Icon(Icons.arrow_forward_rounded, color: c.onPastel, semanticLabel: l10n.recapOpen),
          IconButton(
            tooltip: l10n.recapDismiss,
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close_rounded, color: c.onPastel, size: 20),
            onPressed: () => ref.read(recapDismissalsProvider.notifier).dismiss(recap.period),
          ),
        ],
      ),
    );
  }
}

/// The recap on its own screen, shareable as an image like a run summary.
class RecapScreen extends ConsumerStatefulWidget {
  final Recap recap;
  const RecapScreen({super.key, required this.recap});

  @override
  ConsumerState<RecapScreen> createState() => _RecapScreenState();
}

class _RecapScreenState extends ConsumerState<RecapScreen> {
  final GlobalKey _shareKey = GlobalKey();
  bool _capturing = false;
  bool _sharing = false;

  Future<void> _share() async {
    if (_capturing || _sharing) return;
    setState(() => _capturing = true);
    try {
      // Let the frame with the footer paint first.
      await Future.delayed(const Duration(milliseconds: 100));
      final boundary = _shareKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3.0);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))?.buffer.asUint8List();
      if (mounted) {
        setState(() {
          _capturing = false;
          _sharing = true;
        });
      }
      if (bytes == null) return;
      final file = File('${(await getTemporaryDirectory()).path}/stride_recap_${widget.recap.period.key}.png');
      await file.writeAsBytes(bytes);
      if (!mounted) return;
      final shareText = context.l10n.recapShareText;
      // ignore: deprecated_member_use
      await Share.shareXFiles([XFile(file.path)], text: shareText);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.summaryShareFailed)));
      }
    } finally {
      if (mounted) {
        setState(() {
          _capturing = false;
          _sharing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    return Scaffold(
      body: NotebookBackground(
        seed: 9,
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 16, 12),
                  child: RepaintBoundary(
                    key: _shareKey,
                    child: Container(
                      // Solid ground so the shared image isn't transparent.
                      color: c.background,
                      padding: const EdgeInsets.all(4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          RecapCard(recap: widget.recap),
                          if (_capturing) ...[
                            const SizedBox(height: 12),
                            Text(l10n.summaryShareFooter, textAlign: TextAlign.center, style: text.labelSmall),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 16, 12),
                child: Row(
                  children: [
                    BrutalCard(
                      width: 58,
                      height: 58,
                      borderRadius: Brutal.radiusSmall,
                      color: c.surface,
                      onTap: () => Navigator.of(context).pop(),
                      child: Icon(Icons.close_rounded, color: c.ink, size: 26),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: BrutalCard(
                        height: 58,
                        borderRadius: Brutal.radiusSmall,
                        color: c.brand,
                        onTap: _share,
                        child: Center(
                          child: _sharing || _capturing
                              ? SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(strokeWidth: 2.5, color: c.onBrand),
                                )
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.ios_share_rounded, color: c.onBrand),
                                    const SizedBox(width: 8),
                                    Text(l10n.recapShare, style: text.headlineSmall?.copyWith(color: c.onBrand)),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The recap itself: headline distance, the numbers, Moop before and after,
/// badges, and the favourite day and time.
class RecapCard extends ConsumerWidget {
  final Recap recap;
  const RecapCard({super.key, required this.recap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final isKm = ref.watch(isKmProvider);
    final unit = isKm ? 'km' : 'mi';
    final tag = _localeTag(context);
    final r = recap;
    final periodLabel = r.period.kind == RecapKind.year
        ? '${r.period.year}'
        : DateFormat.yMMMM(tag).format(r.period.start).toUpperCase();

    Widget row(Widget a, Widget b) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Expanded(child: a), const SizedBox(width: 6), Expanded(child: b)],
        );

    // Any date in the favourite weekday, for its localized name.
    final weekdayName = DateFormat.EEEE(tag).format(DateTime(2026, 6, r.favouriteWeekday)); // 1 June 2026 is a Monday
    final dayPart = switch (r.favouriteDayPart) {
      DayPart.morning => l10n.recapMorning,
      DayPart.afternoon => l10n.recapAfternoon,
      DayPart.evening => l10n.recapEvening,
      DayPart.night => l10n.recapNight,
    };

    return BrutalCard(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(periodLabel, style: text.labelSmall),
          const SizedBox(height: 4),
          Text(recapTitle(context, r), style: text.displaySmall),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(_distance(context, r.distanceMeters, isKm: isKm),
                      style: text.displayLarge?.copyWith(fontSize: 60, height: 1)),
                ),
              ),
              const SizedBox(width: 8),
              BrutalPill(text: unit.toUpperCase(), color: c.butter),
            ],
          ),
          const SizedBox(height: 14),
          row(
            _Tile(color: c.sky, label: l10n.recapRuns, value: '${r.runs}'),
            _Tile(color: c.blush, label: l10n.recapTime, value: zoneDuration(l10n, r.seconds)),
          ),
          const SizedBox(height: 6),
          row(
            _Tile(
              color: c.sage,
              label: l10n.recapLongestRun,
              value: '${_distance(context, r.longestRunMeters, isKm: isKm, digits: 2)} $unit',
            ),
            _Tile(color: c.butter, label: l10n.recapBestStreak, value: l10n.recapStreakDays(r.bestStreakDays)),
          ),
          const SizedBox(height: 6),
          row(
            _Tile(color: c.surfaceAlt, label: l10n.recapFavouriteDay, value: weekdayName),
            _Tile(color: c.surfaceAlt, label: l10n.recapFavouriteTime, value: dayPart),
          ),
          const SizedBox(height: 16),
          Text(l10n.recapMoop, style: text.labelSmall),
          const SizedBox(height: 6),
          Row(
            children: [
              Moop(size: 56, animate: false, mood: MoopMood.idle, growth: Levels.growthFor(r.levelBefore)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.arrow_forward_rounded, color: c.inkMuted),
              ),
              Moop(size: 56, animate: false, mood: MoopMood.excited, growth: Levels.growthFor(r.levelAfter)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  r.levelsGained > 0
                      ? l10n.recapLevelChange(r.levelBefore, r.levelAfter)
                      : l10n.recapLevelSame(r.levelAfter),
                  style: text.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(l10n.recapBadges, style: text.labelSmall),
          const SizedBox(height: 8),
          if (r.badges.isEmpty)
            Text(l10n.recapNoBadges, style: text.bodyMedium?.copyWith(color: c.inkMuted))
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final id in r.badges) SizedBox(width: 72, child: BadgeTile(id: id, earned: true)),
              ],
            ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  final Color color;
  final String label;
  final String value;
  const _Tile({required this.color, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final fg = textOn(color);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: Brutal.box(c, color: color, radius: Brutal.radiusSmall, shadow: 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: text.labelSmall?.copyWith(color: fg), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: text.headlineSmall?.copyWith(color: fg)),
          ),
        ],
      ),
    );
  }
}
