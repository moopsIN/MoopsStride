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

  /// The first point of a track segment after the first: a pause.
  final bool newSegment;
  const GpxPoint(this.position, this.time, [this.elevation, this.newSegment = false]);
}

/// The timed points of a GPX file and the activity type it declares, if any.
class GpxTrack {
  final List<GpxPoint> points;
  final String? type;
  const GpxTrack(this.points, this.type);
}

/// An imported run, and whether it looks like something other than a run
/// or walk (the app asks before saving those: a bike ride would take the
/// records).
class GpxImportResult {
  final ActivityModel run;

  /// `<trk><type>` as written in the file.
  final String? declaredType;

  const GpxImportResult(this.run, this.declaredType);

  /// The file says it's something other than travel on foot.
  bool get notOnFoot {
    final t = declaredType?.trim().toLowerCase();
    if (t == null || t.isEmpty) return false;
    // Strava writes numbers: 9 run, 10 walk.
    if (t == '9' || t == '10') return false;
    const foot = ['run', 'walk', 'hik', 'jog', 'trail', 'foot', 'trek', 'stroll'];
    return !foot.any(t.contains);
  }

  /// Faster on average than anyone runs for long.
  bool get tooFast => run.avgSpeedKmH > GpxImport.maxFootAverageKmH;

  bool get suspicious => notOnFoot || tooFast;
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

  /// An average above this asks before saving (probably not on foot).
  static const double maxFootAverageKmH = 20;

  /// A point this far ahead of the last one, faster than any runner, is a
  /// GPS jump and skipped. GPX has no accuracy to filter on instead.
  static const double maxPointSpeedMs = 12;

  /// The timed track points of a GPX file, in order, and its declared type.
  /// Points without a time or a valid position are skipped, as are points
  /// going back in time. Each `<trkseg>` after the first starts with a pause.
  static GpxTrack parse(Uint8List bytes) {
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
    // Track points grouped by segment (a file without <trkseg> is one).
    final segments = doc.rootElement.findAllElements('trkseg', namespaceUri: '*').toList();
    final groups = segments.isEmpty
        ? [doc.rootElement.findAllElements('trkpt', namespaceUri: '*').toList()]
        : [for (final seg in segments) seg.findElements('trkpt', namespaceUri: '*').toList()];
    var segmentStart = false;
    for (final (g, group) in groups.indexed) {
      segmentStart = g > 0;
      for (final pt in group) {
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
        points.add(
          GpxPoint(
            LatLng(lat, lon),
            time.toLocal(),
            ele != null && ele.isFinite ? ele : null,
            segmentStart && points.isNotEmpty,
          ),
        );
        segmentStart = false;
      }
    }
    if (points.isEmpty && anyPosition) throw const GpxImportException(GpxError.noTimestamps);
    if (points.length < minPoints) throw const GpxImportException(GpxError.tooFewPoints);
    final trk = doc.rootElement.findAllElements('trk', namespaceUri: '*').firstOrNull;
    final type = trk == null ? null : _child(trk, 'type')?.trim();
    return GpxTrack(points, type == null || type.isEmpty ? null : type);
  }

  static String? _child(XmlElement e, String name) => e.findElements(name, namespaceUri: '*').firstOrNull?.innerText;

  /// Turns a GPX file into a run, the way the app records one: the same
  /// GPS filtering, splits in [splitUnitMeters], calories from [body], and
  /// 5-second samples (so imported runs get a breakdown and count towards
  /// records). Throws [GpxImportException].
  static GpxImportResult read(
    Uint8List bytes, {
    required BodyProfile body,
    required double splitUnitMeters,
    required String id,
  }) {
    final track = parse(bytes);
    return GpxImportResult(
      runFromPoints(track.points, body: body, splitUnitMeters: splitUnitMeters, id: id),
      track.type,
    );
  }

  /// [read] without the type check, for tests and callers that don't ask.
  static ActivityModel toRun(
    Uint8List bytes, {
    required BodyProfile body,
    required double splitUnitMeters,
    required String id,
  }) => read(bytes, body: body, splitUnitMeters: splitUnitMeters, id: id).run;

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
    var paused = 0.0; // clock seconds in pauses
    var kcal = 0.0;
    GpxPoint? anchor; // last point the route took, for the jump check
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
      var pause = false;
      if (i > 0) {
        final gap = p.time.difference(points[i - 1].time);
        if (gap > pauseGap || p.newSegment) {
          // A pause: neither its time nor the distance across it counts.
          pause = true;
          paused += gap.inMilliseconds / 1000;
          samples.markGap(pausedSeconds: paused.round());
          // Unlike a live fix (possibly a stale one right after resuming),
          // a GPX point is timed: one where the last stretch ended means
          // there's no jump to leave out, so the route carries straight on.
          final last = route.points.isEmpty ? null : route.points.last;
          if (last == null || haversineMeters(last, p.position) >= RouteRecorder.minMoveMeters) route.markGap();
        } else {
          active += gap.inMilliseconds / 1000;
        }
      }
      // Skip a point that would need superhuman speed to reach (a GPS jump);
      // its time still counts.
      final a = anchor;
      final jump =
          !pause &&
          a != null &&
          haversineMeters(a.position, p.position) >
              GpxImport.maxPointSpeedMs * p.time.difference(a.time).inMilliseconds / 1000 + RouteRecorder.minMoveMeters;
      if (!jump && route.add(p.position)) anchor = p;
      anchor ??= p;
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
    final recorded = samples.snapshot.withRouteBreaks(route.breaks);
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
