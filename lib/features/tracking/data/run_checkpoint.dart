import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/run_samples.dart';
import 'package:stride/features/tracking/models/split.dart';

/// A snapshot of a run in progress, so it survives the app being killed.
class RunCheckpoint {
  final DateTime startTime;
  final Duration elapsed;
  final List<LatLng> route;
  final double distanceMeters;
  final int steps;
  final double calories;
  final SplitRecorder splits;

  /// Null in checkpoints written before 1.2.
  final RunSamples? samples;

  const RunCheckpoint({
    required this.startTime,
    required this.elapsed,
    required this.route,
    required this.distanceMeters,
    required this.steps,
    required this.calories,
    required this.splits,
    this.samples,
  });

  Map<String, dynamic> toJson() => {
        'v': 2,
        'start': startTime.millisecondsSinceEpoch,
        'elapsed_ms': elapsed.inMilliseconds,
        'route': encodeRoute(route),
        'distance': distanceMeters,
        'steps': steps,
        'calories': calories,
        'splits': splits.toJson(),
        if (samples != null) 'samples': samples!.encode(),
      };

  static RunCheckpoint? fromJson(Map<String, dynamic> j) {
    try {
      return RunCheckpoint(
        startTime: DateTime.fromMillisecondsSinceEpoch((j['start'] as num).toInt()),
        elapsed: Duration(milliseconds: (j['elapsed_ms'] as num).toInt()),
        route: decodeRoute(j['route']),
        distanceMeters: (j['distance'] as num).toDouble(),
        steps: (j['steps'] as num).toInt(),
        calories: (j['calories'] as num).toDouble(),
        splits: SplitRecorder.fromJson(j['splits'] as Map<String, dynamic>),
        // Unreadable samples cost the breakdown, not the run.
        samples: RunSamples.decode(j['samples']),
      );
    } catch (e) {
      debugPrint('Discarding unreadable run checkpoint: $e');
      return null;
    }
  }
}

/// Keeps at most one [RunCheckpoint] in a file. Writes go to a temp file
/// and are renamed into place, so a kill mid-write can't corrupt the last
/// good snapshot. All failures are logged and swallowed: losing a checkpoint
/// must never interrupt the run itself.
class RunCheckpointStore {
  @visibleForTesting
  static Directory? directoryOverride;

  /// Operations run one at a time, so a slow save can't land after a
  /// [clear] and bring a finished run back.
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() op) {
    final result = _tail.then((_) => op());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<File> _file() async {
    final dir = directoryOverride ?? await getApplicationSupportDirectory();
    return File('${dir.path}/active_run.json');
  }

  Future<void> save(RunCheckpoint checkpoint) => _serial(() async {
    try {
      final file = await _file();
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(checkpoint.toJson()), flush: true);
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('Could not save run checkpoint: $e');
    }
  });

  Future<RunCheckpoint?> load() => _serial(() async {
    try {
      final file = await _file();
      if (!await file.exists()) return null;
      return RunCheckpoint.fromJson(jsonDecode(await file.readAsString()) as Map<String, dynamic>);
    } catch (e) {
      debugPrint('Could not read run checkpoint: $e');
      return null;
    }
  });

  Future<void> clear() => _serial(() async {
    try {
      final file = await _file();
      if (await file.exists()) await file.delete();
    } catch (e) {
      debugPrint('Could not clear run checkpoint: $e');
    }
  });
}
