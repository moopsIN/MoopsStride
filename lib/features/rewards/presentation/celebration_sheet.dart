import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/core/widgets/primary_button.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/features/progress/domain/records.dart';
import 'package:stride/features/progress/presentation/record_labels.dart';
import 'package:stride/features/rewards/domain/badges.dart';
import 'package:stride/features/rewards/presentation/badge_labels.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/features/rewards/domain/unlocks.dart';
import 'package:stride/features/rewards/presentation/rewards_widgets.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';

/// Shows every unlock from one run in a single sheet, one at a time: the
/// level-up first, then badges in catalogue order, then beaten records.
Future<void> showCelebration(BuildContext context, Unlocks unlocks) {
  if (unlocks.isEmpty) return Future.value();
  HapticFeedback.heavyImpact();
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (_) => CelebrationSheet(unlocks: unlocks),
  );
}

class CelebrationSheet extends ConsumerStatefulWidget {
  final Unlocks unlocks;
  const CelebrationSheet({super.key, required this.unlocks});

  @override
  ConsumerState<CelebrationSheet> createState() => _CelebrationSheetState();
}

class _CelebrationSheetState extends ConsumerState<CelebrationSheet> with SingleTickerProviderStateMixin {
  late final AnimationController _confetti =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  int _index = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !MediaQuery.of(context).disableAnimations) _confetti.forward();
    });
  }

  @override
  void dispose() {
    _confetti.dispose();
    super.dispose();
  }

  bool get _isLevelStep => widget.unlocks.newLevel != null && _index == 0;

  int get _levelSteps => widget.unlocks.newLevel != null ? 1 : 0;

  /// Null when the current step is the level-up or a record.
  BadgeId? get _badge {
    final i = _index - _levelSteps;
    return i >= 0 && i < widget.unlocks.badges.length ? widget.unlocks.badges[i] : null;
  }

  /// Null unless the current step is a record.
  RecordEntry? get _record {
    final i = _index - _levelSteps - widget.unlocks.badges.length;
    return i >= 0 && i < widget.unlocks.records.length ? widget.unlocks.records[i] : null;
  }

  void _next() {
    if (_index + 1 >= widget.unlocks.count) {
      Navigator.of(context).pop();
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() => _index++);
    _confetti.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final total = widget.unlocks.count;
    final level = widget.unlocks.newLevel;
    final l10n = context.l10n;

    final String kicker;
    final String title;
    final String subtitle;
    final Widget art;
    final badge = _badge;
    final record = _record;
    if (_isLevelStep) {
      kicker = l10n.celebrationLevelUp;
      title = l10n.celebrationLevelTitle(level!);
      subtitle = l10n.celebrationLevelSubtitle;
      art = Moop(size: 130, mood: MoopMood.excited, growth: Levels.growthFor(level));
    } else if (badge != null) {
      kicker = l10n.celebrationNewBadge;
      title = badgeHeadline(badge, l10n);
      subtitle = badgeDescription(l10n, badge);
      art = SizedBox(width: 130, child: BadgeTile(id: badge, earned: true));
    } else {
      final r = record!;
      final isKm = ref.watch(isKmProvider);
      kicker = l10n.celebrationNewRecord;
      title = switch (r.id) {
        RecordId.fastest1k => l10n.celebrationRecordFastest1k,
        RecordId.fastest5k => l10n.celebrationRecordFastest5k,
        RecordId.fastest10k => l10n.celebrationRecordFastest10k,
        RecordId.fastestHalf => l10n.celebrationRecordFastestHalf,
        _ => l10n.celebrationRecordLongestRun,
      };
      final previous = r.previous;
      subtitle = previous == null
          ? recordValue(context, r, isKm: isKm)
          : l10n.celebrationRecordSubtitle(
              recordValue(context, r, isKm: isKm), recordValue(context, previous, isKm: isKm));
      art = const Moop(size: 130, mood: MoopMood.excited);
    }

    return SafeArea(
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _confetti,
                builder: (context, _) => CustomPaint(
                  painter: _ConfettiPainter(
                    progress: _confetti.value,
                    colors: [c.butter, c.blush, c.sky, c.sage, c.coral],
                    outline: c.outline,
                    seed: _index,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 28, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Text(
                    kicker,
                    style: text.labelMedium?.copyWith(letterSpacing: 2),
                  ),
                ),
                const SizedBox(height: 16),
                Center(child: KeyedSubtree(key: ValueKey(_index), child: art)),
                const SizedBox(height: 18),
                Text(title, style: text.displaySmall, textAlign: TextAlign.center),
                const SizedBox(height: 6),
                Text(subtitle, style: text.bodyLarge?.copyWith(color: c.inkMuted), textAlign: TextAlign.center),
                const SizedBox(height: 22),
                if (total > 1) ...[
                  Text(l10n.celebrationStepCount(_index + 1, total), style: text.labelSmall, textAlign: TextAlign.center),
                  const SizedBox(height: 10),
                ],
                PrimaryButton(
                  text: _index + 1 < total ? l10n.commonNext : l10n.celebrationNice,
                  color: c.butter,
                  onPressed: _next,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A one-shot burst of outlined pastel confetti falling from the top.
class _ConfettiPainter extends CustomPainter {
  final double progress;
  final List<Color> colors;
  final Color outline;
  final int seed;

  _ConfettiPainter({required this.progress, required this.colors, required this.outline, required this.seed});

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || progress >= 1) return;
    final random = math.Random(seed * 7919 + 17);
    final fade = progress > 0.75 ? (1 - progress) / 0.25 : 1.0;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = outline.withValues(alpha: fade);
    for (var i = 0; i < 36; i++) {
      final x0 = random.nextDouble() * size.width;
      final drift = (random.nextDouble() - 0.5) * 80;
      final speed = 0.6 + random.nextDouble() * 0.6;
      final spin = (random.nextDouble() - 0.5) * 10;
      // Confetti stays in the top half, clear of the title and text.
      final y = -20 + progress * speed * size.height * 0.5;
      final x = x0 + drift * progress;
      final rect = Rect.fromCenter(center: Offset.zero, width: 10, height: 6);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(spin * progress);
      canvas.drawRect(rect, Paint()..color = colors[i % colors.length].withValues(alpha: fade));
      canvas.drawRect(rect, stroke);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.progress != progress || old.seed != seed;
}
