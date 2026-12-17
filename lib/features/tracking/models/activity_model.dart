import 'dart:convert';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/models/best_efforts.dart';
import 'package:stride/features/tracking/models/run_samples.dart';
import 'package:stride/features/tracking/models/split.dart';

/// Route as JSON `[[lat, lng], …]`. Six decimals (~0.1 m) is far finer
/// than GPS accuracy and keeps long routes well under Firestore's doc limit.
String encodeRoute(List<LatLng> points) {
  double r(double v) => (v * 1e6).round() / 1e6;
  return jsonEncode([for (final p in points) [r(p.latitude), r(p.longitude)]]);
}

List<LatLng> decodeRoute(Object? json) {
  if (json is! String) return [];
  try {
    return [
      for (final p in jsonDecode(json) as List)
        LatLng(((p as List)[0] as num).toDouble(), (p[1] as num).toDouble()),
    ];
  } catch (_) {
    return [];
  }
}

class ActivityModel {
  final String id;
  final String type; // 'run' or 'walk'
  final DateTime startTime;
  final DateTime endTime;
  final double distanceMeters;
  final int durationSeconds;
  final double avgPace;
  final double caloriesEstimate;
  final List<LatLng> routePoints;
  final int steps;
  final bool synced;
  final List<Split> splits;
  /// Length of a full split (1000 m or one mile), fixed when the run was recorded.
  final double splitUnitMeters;

  /// 5-second samples behind the run breakdown. Null for runs recorded
  /// before 1.2, and in summary rows (which leave the column out).
  final RunSamples? samples;

  /// Metres climbed, or null when the run had no altitude data.
  final double? elevationGainMeters;

  /// As stored in the local `best_efforts` column (summary rows carry it,
  /// though not the samples).
  final BestEfforts? _storedBestEfforts;

  /// Best times over the record distances: stored, or worked out from the
  /// samples. Null for runs without samples (records then use the average).
  late final BestEfforts? bestEfforts =
      _storedBestEfforts ?? (samples == null || samples!.isEmpty ? null : BestEfforts.fromSamples(samples!));

  double get avgSpeedKmH {
    if (durationSeconds == 0) return 0.0;
    final hours = durationSeconds / 3600.0;
    return (distanceMeters / 1000.0) / hours;
  }

  ActivityModel({
    required this.id,
    required this.type,
    required this.startTime,
    required this.endTime,
    required this.distanceMeters,
    required this.durationSeconds,
    required this.avgPace,
    required this.caloriesEstimate,
    required this.routePoints,
    this.steps = 0,
    this.synced = false,
    this.splits = const [],
    this.splitUnitMeters = 1000,
    this.samples,
    this.elevationGainMeters,
    BestEfforts? bestEfforts,
  }) : _storedBestEfforts = bestEfforts;

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'type': type,
      'start_time': startTime.millisecondsSinceEpoch,
      'end_time': endTime.millisecondsSinceEpoch,
      'distance_meters': distanceMeters,
      'duration_seconds': durationSeconds,
      'avg_pace': avgPace,
      'calories_estimate': caloriesEstimate,
      'route_polyline': encodeRoute(routePoints),
      'steps': steps,
      'synced': synced ? 1 : 0,
      'splits': splits.isEmpty
          ? null
          : jsonEncode({
              'unit': splitUnitMeters,
              'splits': splits.map((x) => [x.distanceMeters, x.durationSeconds]).toList(),
            }),
      'samples': samples == null || samples!.isEmpty ? null : samples!.encode(),
      'elevation_gain': elevationGainMeters,
      // Local only (never synced): saves reading samples for records.
      'best_efforts': bestEfforts?.encode(),
    };
  }

  /// Numbers are read as `num`: a whole double can come back as an int
  /// (e.g. after a Firestore round trip).
  factory ActivityModel.fromMap(Map<String, dynamic> map) {
    final parsedRoute = decodeRoute(map['route_polyline']);

    var splits = <Split>[];
    double splitUnit = 1000;
    if (map['splits'] is String) {
      try {
        final decoded = jsonDecode(map['splits'] as String) as Map<String, dynamic>;
        splitUnit = (decoded['unit'] as num).toDouble();
        splits = (decoded['splits'] as List)
            .map((x) => Split((x[0] as num).toDouble(), (x[1] as num).toInt()))
            .toList();
      } catch (e) {
        // Malformed splits only cost the splits view, not the run.
      }
    }

    return ActivityModel(
      id: map['id'] as String,
      type: map['type'] as String,
      startTime: DateTime.fromMillisecondsSinceEpoch((map['start_time'] as num).toInt()),
      endTime: DateTime.fromMillisecondsSinceEpoch((map['end_time'] as num).toInt()),
      distanceMeters: (map['distance_meters'] as num).toDouble(),
      durationSeconds: (map['duration_seconds'] as num).toInt(),
      avgPace: (map['avg_pace'] as num).toDouble(),
      caloriesEstimate: (map['calories_estimate'] as num).toDouble(),
      routePoints: parsedRoute,
      steps: (map['steps'] as num?)?.toInt() ?? 0,
      synced: map['synced'] == 1,
      splits: splits,
      splitUnitMeters: splitUnit,
      samples: RunSamples.decode(map['samples']),
      elevationGainMeters: (map['elevation_gain'] as num?)?.toDouble(),
      bestEfforts: BestEfforts.decode(map['best_efforts']),
    );
  }
}
