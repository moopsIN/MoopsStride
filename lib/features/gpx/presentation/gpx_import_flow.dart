import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/gpx/data/gpx_files.dart';
import 'package:stride/features/gpx/domain/gpx_import.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/features/progress/providers/progress_provider.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/tracking/domain/calories.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/presentation/run_summary_screen.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';
import 'package:stride/l10n/l10n.dart';

String gpxErrorMessage(AppLocalizations l10n, GpxError error) => switch (error) {
      GpxError.notGpx => l10n.gpxErrorNotGpx,
      GpxError.noTimestamps => l10n.gpxErrorNoTimes,
      GpxError.tooFewPoints => l10n.gpxErrorTooFew,
      GpxError.tooLarge => l10n.gpxErrorTooLarge,
    };

/// Parses off the main thread. A separate function so the closure sent to
/// the isolate captures only these (sendable) values, never the UI's.
Future<GpxImportResult> _parseInBackground(Uint8List bytes, BodyProfile body, double unit, String id) =>
    Isolate.run(() => GpxImport.read(bytes, body: body, splitUnitMeters: unit, id: id));

/// Lets the user pick a .gpx file and imports it.
Future<void> pickAndImportGpx(BuildContext context, WidgetRef ref) async {
  final bytes = await ref.read(gpxFilesProvider).pick();
  if (bytes == null || !context.mounted) return;
  await importGpxBytes(context, ref, bytes);
}

/// Imports a GPX file as a run: parsed off the main thread, checked for a
/// duplicate (asks first), saved and synced like any run. Imported runs
/// count for streaks, records and badges but are never celebrated, like
/// synced history.
Future<void> importGpxBytes(BuildContext context, WidgetRef ref, Uint8List bytes) async {
  final l10n = context.l10n;
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  void say(String text, {SnackBarAction? action}) {
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  say(l10n.gpxImporting);
  final body = bodyOf(ref.read(profileProvider).value);
  final unit = ref.read(isKmProvider) ? 1000.0 : kmPerMile * 1000;
  final id = const Uuid().v4();
  final GpxImportResult result;
  try {
    result = await _parseInBackground(bytes, body, unit, id);
  } on GpxImportException catch (e) {
    say(gpxErrorMessage(l10n, e.error));
    return;
  } catch (e) {
    debugPrint('GPX import failed: $e');
    say(l10n.gpxErrorRead);
    return;
  }
  if (!context.mounted) return;
  final run = result.run;

  // A ride or a drive would take the records: ask first.
  if (result.suspicious) {
    messenger.clearSnackBars();
    final isKm = ref.read(isKmProvider);
    final speed = '${formatSpeed(run.avgSpeedKmH, isKm: isKm, decimalSeparator: context.decimalSeparator)} '
        '${speedUnit(SpeedDisplay.speed, isKm: isKm)}';
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.gpxSuspiciousTitle),
        content: Text(l10n.gpxSuspiciousBody(speed)),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(l10n.commonCancel)),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(l10n.gpxImportAnyway)),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
  }

  final existing = (await LocalDatabase.instance.getActivitySummaries()).map(ActivityModel.fromMap);
  final duplicate = GpxImport.duplicateOf(run, existing);
  if (duplicate != null) {
    if (!context.mounted) return;
    messenger.clearSnackBars();
    final date = '${context.mediumDate(duplicate.startTime)} · ${context.clockTime(duplicate.startTime)}';
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.gpxDuplicateTitle),
        content: Text(l10n.gpxDuplicateBody(date)),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(l10n.commonCancel)),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(l10n.gpxImportAnyway)),
        ],
      ),
    );
    if (go != true) return;
  }

  await LocalDatabase.instance.insertActivity(run.toMap());
  ref.read(syncEngineProvider).syncUnsyncedActivities();
  ref.read(progressProvider.notifier).refresh();
  say(
    l10n.gpxImported,
    action: SnackBarAction(
      label: l10n.gpxView,
      onPressed: () => navigator.push(MaterialPageRoute(builder: (_) => RunSummaryScreen(activity: run))),
    ),
  );
}
