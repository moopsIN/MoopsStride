import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/route_recorder.dart';
import 'package:stride/features/tracking/models/run_samples.dart';
import 'package:xml/xml.dart';

/// Said in the file's metadata when point times were spread evenly by
/// distance (runs from before 1.2 have no per-point times).
const gpxEstimatedTimesNote = 'Point times estimated from distance (recorded without samples).';

/// The run as a GPX 1.1 track: every route point with a time, plus
/// elevation when the run has samples, and one `<trkseg>` per stretch
/// between pauses. Runs with samples get each point's clock time from the
/// samples (moving time plus the time paused before it); older runs spread
/// time evenly by distance and say so in the metadata.
String gpxFor(ActivityModel run, {String creator = 'Stride by Moops'}) {
  final points = run.routePoints;
  final samples = run.samples;
  final timed = samples != null && samples.length >= 2;

  final breaks = (samples?.routeBreaks ?? const <int>[]).toSet();

  // Where each point sits along the route, as a share of its length; the
  // jump across a pause isn't part of it (as in the run's distance).
  final along = <double>[0];
  for (var i = 1; i < points.length; i++) {
    along.add(along.last + (breaks.contains(i) ? 0 : haversineMeters(points[i - 1], points[i])));
  }
  final length = along.isEmpty ? 0.0 : along.last;
  double share(int i) => length > 0 ? along[i] / length : (points.length > 1 ? i / (points.length - 1) : 0);

  // Each stretch after a pause follows the pause it came from: when the
  // route's stretches and the samples' segments line up one to one (the
  // usual case), stretch k starts after pausedBefore[k - 1].
  final sortedBreaks = breaks.toList()..sort();
  final stretchPause = timed && samples.pausedBefore.length == sortedBreaks.length
      ? [0, ...samples.pausedBefore]
      : null;

  DateTime timeAt(int i, int stretch) {
    if (!timed) {
      final total = run.endTime.difference(run.startTime).inMilliseconds;
      return run.startTime.add(Duration(milliseconds: (share(i) * total).round()));
    }
    final t = _timeAtDistance(samples, share(i) * samples.samples.last.d);
    var paused = samples.pausedBeforeTime(t);
    if (stretchPause != null && stretchPause[stretch] > paused) paused = stretchPause[stretch];
    final clockSeconds = t + paused;
    return run.startTime.add(Duration(milliseconds: (clockSeconds * 1000).round()));
  }

  double? eleAt(int i) {
    if (!timed) return null;
    return _altitudeAt(samples, _timeAtDistance(samples, share(i) * samples.samples.last.d));
  }

  String fmt(double v) => v.toStringAsFixed(6);
  final builder = XmlBuilder()..processing('xml', 'version="1.0" encoding="UTF-8"');
  builder.element('gpx', nest: () {
    builder
      ..attribute('version', '1.1')
      ..attribute('creator', creator)
      ..attribute('xmlns', 'http://www.topografix.com/GPX/1/1');
    builder.element('metadata', nest: () {
      builder.element('name', nest: run.type == 'walk' ? 'Walk' : 'Run');
      if (!timed) builder.element('desc', nest: gpxEstimatedTimesNote);
      builder.element('time', nest: _iso(run.startTime));
    });
    builder.element('trk', nest: () {
      builder.element('name', nest: run.type == 'walk' ? 'Walk' : 'Run');
      builder.element('type', nest: run.type == 'walk' ? 'walking' : 'running');
      var i = 0;
      for (final (k, stretch) in routeStretches(points, sortedBreaks).indexed) {
        builder.element('trkseg', nest: () {
          for (final LatLng p in stretch) {
            final index = i++;
            builder.element('trkpt', nest: () {
              builder
                ..attribute('lat', fmt(p.latitude))
                ..attribute('lon', fmt(p.longitude));
              final ele = eleAt(index);
              if (ele != null) builder.element('ele', nest: ele.toStringAsFixed(1));
              builder.element('time', nest: _iso(timeAt(index, k)));
            });
          }
        });
      }
    });
  });
  return builder.buildDocument().toXmlString(pretty: true);
}

String _iso(DateTime t) => t.toUtc().toIso8601String();

/// Moving seconds at which the samples reached [meters] (the earliest, if
/// the runner stood still there).
double _timeAtDistance(RunSamples samples, double meters) {
  final s = samples.samples;
  if (meters <= s.first.d) return s.first.t.toDouble();
  for (var i = 1; i < s.length; i++) {
    if (s[i].d >= meters) {
      final a = s[i - 1], b = s[i];
      if (b.d <= a.d) return b.t.toDouble();
      return a.t + (meters - a.d) / (b.d - a.d) * (b.t - a.t);
    }
  }
  return s.last.t.toDouble();
}

/// Altitude at moving second [t], between the nearest samples that have one.
double? _altitudeAt(RunSamples samples, double t) {
  final s = samples.samples;
  RunSample? before, after;
  for (final x in s) {
    if (x.alt == null) continue;
    if (x.t <= t) {
      before = x;
    } else {
      after = x;
      break;
    }
  }
  if (before == null) return after?.alt;
  if (after == null || after.t == before.t) return before.alt;
  return before.alt! + (after.alt! - before.alt!) * (t - before.t) / (after.t - before.t);
}
