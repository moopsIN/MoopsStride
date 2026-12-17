import 'package:flutter/widgets.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/progress/domain/records.dart';
import 'package:stride/l10n/l10n.dart';

String recordLabel(AppLocalizations l10n, RecordId id) => switch (id) {
      RecordId.fastest1k => l10n.recordFastest1k,
      RecordId.fastest5k => l10n.recordFastest5k,
      RecordId.fastest10k => l10n.recordFastest10k,
      RecordId.fastestHalf => l10n.recordFastestHalf,
      RecordId.longestRun => l10n.recordLongestRun,
      RecordId.longestStreak => l10n.recordLongestStreak,
      RecordId.biggestWeek => l10n.recordBiggestWeek,
    };

/// A record's value: a time for the fastest distances, a distance in the
/// user's unit for the longest run and biggest week, days for the streak.
String recordValue(BuildContext context, RecordEntry e, {required bool isKm}) {
  if (e.id.isFastest) return formatDuration(e.value.round());
  if (e.id == RecordId.longestStreak) return context.l10n.recordStreakDays(e.value.round());
  final unit = isKm ? 1000 : kmPerMile * 1000;
  return '${context.fixed(e.value / unit, 2)} ${isKm ? 'km' : 'mi'}';
}
