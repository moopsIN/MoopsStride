import 'dart:convert';
import 'dart:typed_data';

import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/domain/calories.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';
import 'package:stride/features/tracking/models/run_samples.dart';
import 'package:stride/features/tracking/models/split.dart';
import 'package:xml/xml.dart';

/// Why a file couldn't be imported; the UI words each one.
enum GpxError {
  /// Not XML, or not a GPX file.
  notGpx,

  /// A track without times can't give a duration or pace.
  noTimestamps,

  /// Fewer than [GpxImport.minPoints] usable track points.
  tooFewPoints,

  /// Over [GpxImport.maxBytes].
  tooLarge,
}

class GpxImportException implements Exception {
  final GpxError error;
  const GpxImportException(this.error);
  @override
  String toString() => 'GpxImportException(${error.name})';
}

/// One timed track point.
class GpxPoint {
  final LatLng position;
  final DateTime time;
  final double? elevation;
  const GpxPoint(this.position, this.time, [this.elevation]);
}

abstract final class GpxImport {
  static const int maxBytes = 10 * 1024 * 1024;
  static const int minPoints = 10;

  /// A gap between points longer than this is a pause: its time and any
  /// distance covered in it don't count.
  static const Duration pauseGap = Duration(minutes: 2);

  /// Imports within this of an existing run's start are probably the same run.
  static const Duration duplicateWindow = Duration(minutes: 1);

  /// Below this, distance over the last minute reads as standing still for
  /// calories (as in live tracking).
  static const double minDistanceForSpeedMeters = 20;

  /// The timed track points of a GPX file, in order. Points without a time
  /// or a valid position are skipped, as are points going back in time.
  static List<GpxPoint> parse(Uint8List bytes) {
    if (bytes.length > maxBytes) throw const GpxImportException(GpxError.tooLarge);
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
    } on XmlException {
      throw const GpxImportException(GpxError.notGpx);
    }
    if (doc.rootElement.localName != 'gpx') throw const GpxImportException(GpxError.notGpx);

    final points = <GpxPoint>[];
    var anyPosition = false;
    for (final pt in doc.rootElement.findAllElements('trkpt', namespaceUri: '*')) {
      final lat = double.tryParse(pt.getAttribute('lat') ?? '');
      final lon = double.tryParse(pt.getAttribute('lon') ?? '');
      if (lat == null || lon == null || !lat.isFinite || !lon.isFinite || lat.abs() > 90 || lon.abs() > 180) {
        continue;
      }
      anyPosition = true;
      final timeText = _child(pt, 'time');
      final time = timeText == null ? null : DateTime.tryParse(timeText.trim());
      if (time == null) continue;
      if (points.isNotEmpty && time.isBefore(points.last.time)) continue;
      final ele = double.tryParse(_child(pt, 'ele')?.trim() ?? '');
      points.add(GpxPoint(LatLng(lat, lon), time.toLocal(), ele != null && ele.isFinite ? ele : null));
    }
    if (points.isEmpty && anyPosition) throw const GpxImportException(GpxError.noTimestamps);
    if (points.length < minPoints) throw const GpxImportException(GpxError.tooFewPoints);
    return points;
  }

  static String? _child(XmlElement e, String name) =>
      e.findElements(name, namespaceUri: '*').firstOrNull?.innerText;

  /// Turns a GPX file into a run, the way the app records one: the same
  /// GPS filtering, splits in [splitUnitMeters], calories from [body], and
  /// 5-second samples (so imported runs get a breakdown and count towards
  /// records). Throws [GpxImportException].
  static ActivityModel toRun(Uint8List bytes, {required BodyProfile body, required double splitUnitMeters, required String id}) =>
      runFromPoints(parse(bytes), body: body, splitUnitMeters: splitUnitMeters, id: id);

  static ActivityModel runFromPoints(
    List<GpxPoint> points, {
    required BodyProfile body,
    required double splitUnitMeters,
    required String id,
  }) {
    final route = RouteRecorder();
    final splits = SplitRecorder(splitUnitMeters);
    final samples = SampleRecorder();
    final speed = RollingSpeed();

    var active = 0.0; // moving seconds
    var kcal = 0.0;
    var lastCalorieTick = 0;
    var lastSampleSlot = 0;

    void tickCalories(int upTo) {
      final seconds = upTo - lastCalorieTick;
      if (seconds <= 0) return;
      final rolling = speed.add(upTo, route.distanceMeters);
      final kmh = route.distanceMeters < minDistanceForSpeedMeters ? 0.0 : rolling;
      kcal += activityCalories(speedKmH: kmh, seconds: seconds.toDouble(), body: body);
      lastCalorieTick = upTo;
    }

    samples.record(RunSample(t: 0, d: 0, kcal: 0, alt: points.first.elevation));
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      if (i > 0) {
        final gap = p.time.difference(points[i - 1].time);
        if (gap > pauseGap) {
          // A pause: neither its time nor the distance across it counts.
          route.markGap();
          samples.markGap();
        } else {
          active += gap.inMilliseconds / 1000;
        }
      }
      route.add(p.position);
      // Calories every 10 s of moving time, from speed over the last
      // minute, as live tracking does.
      while (active - lastCalorieTick >= 10) {
        tickCalories(lastCalorieTick + 10);
      }
      final t = active.round();
      splits.update(route.distanceMeters, t);
      final slot = t ~/ RunSamples.intervalSeconds;
      if (slot > lastSampleSlot) {
        lastSampleSlot = slot;
        samples.record(RunSample(t: t, d: route.distanceMeters, kcal: kcal, alt: p.elevation));
      }
    }
    final duration = active.round();
    tickCalories(duration);
    final distance = route.distanceMeters;
    samples.record(RunSample(t: duration, d: distance, kcal: kcal, alt: points.last.elevation));

    final avgKmH = duration > 0 ? distance / duration * 3.6 : 0.0;
    final recorded = samples.snapshot;
    return ActivityModel(
      id: id,
      type: avgKmH > 0 && avgKmH < 6.5 ? 'walk' : 'run',
      startTime: points.first.time,
      endTime: points.last.time,
      distanceMeters: distance,
      durationSeconds: duration,
      avgPace: distance > 0 ? (duration / 60) / (distance / 1000) : 0,
      caloriesEstimate: kcal,
      routePoints: route.points,
      splits: splits.finish(distance, duration),
      splitUnitMeters: splitUnitMeters,
      samples: recorded,
      elevationGainMeters: recorded.elevationGain,
    );
  }

  /// An existing run starting within [duplicateWindow] of [imported].
  static ActivityModel? duplicateOf(ActivityModel imported, Iterable<ActivityModel> existing) {
    for (final r in existing) {
      if (r.startTime.difference(imported.startTime).abs() <= duplicateWindow) return r;
    }
    return null;
  }
}
