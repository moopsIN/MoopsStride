import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Great-circle distance in meters (haversine).
double haversineMeters(LatLng start, LatLng end) {
  const r = 6371000.0;
  final phi1 = start.latitude * math.pi / 180;
  final phi2 = end.latitude * math.pi / 180;
  final dPhi = (end.latitude - start.latitude) * math.pi / 180;
  final dLambda = (end.longitude - start.longitude) * math.pi / 180;
  final a = math.sin(dPhi / 2) * math.sin(dPhi / 2) +
      math.cos(phi1) * math.cos(phi2) * math.sin(dLambda / 2) * math.sin(dLambda / 2);
  return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}

/// [points] cut at [breaks] (indices that start a new stretch after a
/// pause), so a map or GPX file doesn't join where the runner went while
/// paused. Out-of-range or unordered breaks are ignored.
List<List<LatLng>> routeStretches(List<LatLng> points, List<int> breaks) {
  final stretches = <List<LatLng>>[];
  var from = 0;
  for (final b in breaks) {
    if (b <= from || b >= points.length) continue;
    stretches.add(points.sublist(from, b));
    from = b;
  }
  if (from < points.length) stretches.add(points.sublist(from));
  return stretches;
}

/// Turns raw GPS fixes into a route and a distance, tuned for walking and
/// running. Pure, so the filtering rules can be tested without a device.
class RouteRecorder {
  /// Fixes with a reported accuracy worse than this (meters), or negative
  /// (invalid), are dropped: they're the main source of phantom distance.
  static const double maxAccuracyMeters = 30.0;

  /// Movement below this between accepted points is treated as drift.
  static const double minMoveMeters = 3.0;

  final List<LatLng> _points;
  final List<int> _breaks;
  double _distance;

  /// Set by [markGap] (on resume): the next fix starts from where the runner
  /// is now, without counting the distance covered while paused.
  bool _gap = false;

  RouteRecorder({List<LatLng> points = const [], double distanceMeters = 0, List<int> breaks = const []})
      : _points = [...points],
        _breaks = [...breaks],
        _distance = distanceMeters;

  List<LatLng> get points => List.unmodifiable(_points);
  double get distanceMeters => _distance;

  /// Indices of points that start a new stretch after a pause: the map
  /// doesn't draw a line into them, and GPX starts a new segment there.
  List<int> get breaks => List.unmodifiable(_breaks);

  void markGap() => _gap = true;

  /// Returns true if the fix was accepted (route and/or distance changed).
  bool add(LatLng point, {double? accuracy}) {
    // NaN compares false with everything, so check it explicitly: one NaN
    // fix would otherwise poison the distance for the rest of the run.
    if (!point.latitude.isFinite || !point.longitude.isFinite) return false;
    if (accuracy != null && (!accuracy.isFinite || accuracy < 0 || accuracy > maxAccuracyMeters)) return false;

    if (_points.isEmpty) {
      _points.add(point);
      _gap = false;
      return true;
    }

    final moved = haversineMeters(_points.last, point);
    if (moved < minMoveMeters) return false;

    _points.add(point);
    if (_gap) {
      _gap = false;
      _breaks.add(_points.length - 1);
    } else {
      _distance += moved;
    }
    return true;
  }
}

/// Speed over the last [window] of moving time, from periodic samples of
/// elapsed seconds and distance. Responds to pace changes within a minute
/// instead of averaging the whole run.
class RollingSpeed {
  final int windowSeconds;
  final List<(int, double)> _samples = [];

  RollingSpeed({this.windowSeconds = 60});

  void reset() => _samples.clear();

  /// Adds a sample and returns the current speed in km/h (0 until there's
  /// enough data).
  double add(int elapsedSeconds, double distanceMeters) {
    _samples.add((elapsedSeconds, distanceMeters));
    while (_samples.length > 2 && elapsedSeconds - _samples[1].$1 >= windowSeconds) {
      _samples.removeAt(0);
    }
    final (t0, d0) = _samples.first;
    final dt = elapsedSeconds - t0;
    if (!distanceMeters.isFinite || !d0.isFinite) return 0;
    if (dt <= 0) return 0;
    final dd = distanceMeters - d0;
    return dd <= 0 ? 0 : (dd / 1000) / (dt / 3600);
  }
}
