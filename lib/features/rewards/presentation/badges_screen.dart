import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/widgets/screen_header.dart';
import 'package:stride/features/rewards/domain/badges.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/features/rewards/presentation/badge_labels.dart';
import 'package:stride/features/rewards/presentation/rewards_widgets.dart';
import 'package:stride/features/rewards/providers/rewards_provider.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';

class BadgesScreen extends ConsumerWidget {
  const BadgesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rewards = ref.watch(rewardsProvider);
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final earned = [for (final id in BadgeId.values) if (rewards.earned.containsKey(id)) id];
    final progressById = {for (final p in rewards.locked) p.id: p};

    Widget grid(List<BadgeId> ids, {required bool isEarned}) => GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
          childAspectRatio: 0.82,
          children: [
            for (final id in ids)
              BadgeTile(
                id: id,
                earned: isEarned,
                progress: progressById[id]?.fraction,
                onTap: () => _showDetail(context, id, rewards),
              ),
          ],
        );

    final lockedIds = [for (final p in rewards.locked) p.id];
    return Scaffold(
      body: NotebookBackground(
        seed: 7,
        child: SafeArea(
          child: Column(
            children: [
              ScreenHeader(title: l10n.badgeScreenTitle),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 16, 28),
                  children: [
                    LevelCard(rewards: rewards),
                    const SizedBox(height: 22),
                    Text(l10n.badgeEarnedCount(earned.length, BadgeId.values.length), style: text.labelSmall),
                    const SizedBox(height: 8),
                    if (earned.isEmpty)
                      Text(l10n.badgeNoneEarned, style: text.bodyMedium)
                    else
                      grid(earned, isEarned: true),
                    if (lockedIds.isNotEmpty) ...[
                      const SizedBox(height: 22),
                      Text(l10n.badgeStillToEarn, style: text.labelSmall),
                      const SizedBox(height: 8),
                      grid(lockedIds, isEarned: false),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showDetail(BuildContext context, BadgeId id, RewardsSnapshot rewards) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final earned = rewards.earned[id];
    final progress = rewards.locked.where((p) => p.id == id).firstOrNull;
    final status = earned != null
        ? l10n.badgeEarnedOn(context.mediumDate(earned.earnedAt))
        : progress != null
            ? badgeHint(context, progress)
            : '';

    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: 120, child: BadgeTile(id: id, earned: earned != null, progress: progress?.fraction)),
              const SizedBox(height: 16),
              Text(badgeHeadline(id, l10n), style: text.headlineLarge, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(badgeDescription(l10n, id), style: text.bodyLarge?.copyWith(color: c.inkMuted), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              Text(
                status.toUpperCase(),
                style: text.labelMedium,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
