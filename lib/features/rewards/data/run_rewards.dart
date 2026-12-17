import 'package:flutter/foundation.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/progress/domain/records.dart';
import 'package:stride/features/rewards/data/rewards_seen_store.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/features/rewards/domain/unlocks.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

/// Saves [run] via [save] and returns what it unlocked: the rewards for the
/// runs on this device before the save, versus after it, plus any personal
/// record it beat. If [save] throws, nothing is recorded or celebrated.
Future<Unlocks> saveRunAndCollectUnlocks({
  required ActivityModel run,
  required Future<void> Function() save,
  required RewardsSeenStore store,
  DateTime? now,
}) async {
  final clock = now ?? DateTime.now();
  final history = (await LocalDatabase.instance.getActivitySummaries())
      .map(ActivityModel.fromMap)
      .where((a) => a.id != run.id)
      .toList();
  final before = RewardsEngine.compute(history, clock);
  await save();
  final after = RewardsEngine.compute([...history, run], clock);
  final unlocks = await store.recordRun(before, after);
  // Records are a bonus: failing to work them out never costs the badges.
  try {
    final beaten = newRecords(
      before: Records.compute(history),
      after: Records.compute([...history, run]),
      runId: run.id,
    );
    return unlocks.withRecords(beaten);
  } catch (e) {
    debugPrint('Could not compute records: $e');
    return unlocks;
  }
}
