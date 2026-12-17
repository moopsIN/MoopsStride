import 'package:flutter/widgets.dart';
import 'package:stride/features/rewards/domain/badges.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/l10n/l10n.dart';

/// Localized badge title, in sentence case ("First stride").
String badgeTitle(AppLocalizations l10n, BadgeId id) => switch (id) {
      BadgeId.firstStride => l10n.badgeTitleFirstStride,
      BadgeId.run5k => l10n.badgeTitleRun5k,
      BadgeId.run10k => l10n.badgeTitleRun10k,
      BadgeId.runHalf => l10n.badgeTitleRunHalf,
      BadgeId.total10 => l10n.badgeTitleTotal10,
      BadgeId.total50 => l10n.badgeTitleTotal50,
      BadgeId.total100 => l10n.badgeTitleTotal100,
      BadgeId.total250 => l10n.badgeTitleTotal250,
      BadgeId.streak3 => l10n.badgeTitleStreak3,
      BadgeId.streak7 => l10n.badgeTitleStreak7,
      BadgeId.streak30 => l10n.badgeTitleStreak30,
      BadgeId.earlyBird => l10n.badgeTitleEarlyBird,
      BadgeId.nightOwl => l10n.badgeTitleNightOwl,
      BadgeId.weekendWarrior => l10n.badgeTitleWeekendWarrior,
    };

/// Localized one-line description of how to earn the badge.
String badgeDescription(AppLocalizations l10n, BadgeId id) => switch (id) {
      BadgeId.firstStride => l10n.badgeDescFirstStride,
      BadgeId.run5k => l10n.badgeDescRun5k,
      BadgeId.run10k => l10n.badgeDescRun10k,
      BadgeId.runHalf => l10n.badgeDescRunHalf,
      BadgeId.total10 => l10n.badgeDescTotal10,
      BadgeId.total50 => l10n.badgeDescTotal50,
      BadgeId.total100 => l10n.badgeDescTotal100,
      BadgeId.total250 => l10n.badgeDescTotal250,
      BadgeId.streak3 => l10n.badgeDescStreak3,
      BadgeId.streak7 => l10n.badgeDescStreak7,
      BadgeId.streak30 => l10n.badgeDescStreak30,
      BadgeId.earlyBird => l10n.badgeDescEarlyBird,
      BadgeId.nightOwl => l10n.badgeDescNightOwl,
      BadgeId.weekendWarrior => l10n.badgeDescWeekendWarrior,
    };

/// Localized progress hint for a locked badge, worded from progress.current
/// and progress.target (metres for distance badges, days for streaks).
String badgeHint(BuildContext context, BadgeProgress progress) {
  final l10n = context.l10n;
  // Round progress down so a locked badge never reads "10.0 / 10.0 km".
  String km(double m) => context.fixed((m / 100).floor() / 10, 1);
  final def = badgeDef(progress.id);
  return switch (def.kind) {
    BadgeKind.firstRun => l10n.badgeHintFirstRun,
    BadgeKind.singleRun => l10n.badgeHintBestRun(km(progress.current), km(progress.target)),
    BadgeKind.lifetime => l10n.badgeHintTotal(km(progress.current), km(progress.target)),
    BadgeKind.streak => l10n.badgeHintStreak(progress.current.toInt(), progress.target.toInt()),
    BadgeKind.timeOfDay => def.id == BadgeId.earlyBird ? l10n.badgeHintEarlyBird : l10n.badgeHintNightOwl,
    BadgeKind.weekend => l10n.badgeHintWeekend,
  };
}
