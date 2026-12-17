import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/gpx/domain/gpx_export.dart';
import 'package:stride/features/gpx/domain/gpx_import.dart';
import 'package:stride/features/tracking/domain/calories.dart';
import 'package:stride/features/tracking/domain/run_breakdown.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

import '../../helpers/synthetic_runs.dart';

Uint8List fixture(String name) => File('test/fixtures/gpx/$name').readAsBytesSync();

ActivityModel import(Uint8List bytes, {double unit = 1000}) =>
    GpxImport.toRun(bytes, body: const BodyProfile(), splitUnitMeters: unit, id: 'imported');

Matcher fails(GpxError error) =>
    throwsA(isA<GpxImportException>().having((e) => e.error, 'error', error));

void main() {
  group('import fixtures', () {
    test('a clean 5 km loop', () {
      final run = import(fixture('clean_5k_loop.gpx'));
      expect(run.distanceMeters, closeTo(5000, 25));
      expect(run.durationSeconds, 1800);
      expect(run.type, 'run');
      expect(run.avgSpeedKmH, closeTo(10, 0.1));
      expect(run.startTime.isAtSameMomentAs(DateTime.utc(2026, 11, 8, 6, 30)), isTrue);
      expect(run.splits.where((s) => s.distanceMeters == 1000).length, greaterThanOrEqualTo(4));
      expect(run.caloriesEstimate, greaterThan(200));
      // Samples like a recorded run, so it gets a breakdown and counts for records.
      expect(run.samples!.samples.last.d, run.distanceMeters);
      expect(run.samples!.samples.last.kcal, run.caloriesEstimate);
      expect(RunBreakdown.of(run).zones.single.zone, EffortZone.run);
      expect(run.elevationGainMeters, greaterThan(5));
    });

    test('a long pause: its time and the ground covered during it don\'t count', () {
      final run = import(fixture('long_pause.gpx'));
      expect(run.durationSeconds, 1440, reason: '2 × 720 s moving, the 10-minute pause excluded');
      expect(run.distanceMeters, closeTo(4000, 20), reason: 'not the 300 m moved while paused');
      expect(run.samples!.segmentStarts, isNotEmpty);
      expect(run.endTime.difference(run.startTime).inSeconds, 1440 + 600);
    });

    test('several track segments a short stop apart join up', () {
      final run = import(fixture('multi_segment.gpx'));
      expect(run.durationSeconds, 360 + 30 + 360, reason: 'a 30 s gap is not a pause');
      expect(run.distanceMeters, closeTo(2000, 10));
    });

    test('time zone offsets are honoured', () {
      final run = import(fixture('timezone_offset.gpx'));
      expect(run.startTime.isAtSameMomentAs(DateTime.utc(2026, 11, 8, 6, 30)), isTrue);
      expect(run.startTime.isUtc, isFalse, reason: 'stored like every other run, in local time');
      expect(run.durationSeconds, 295);
    });

    test('miles users get mile splits', () {
      final run = import(fixture('clean_5k_loop.gpx'), unit: 1609.344);
      expect(run.splitUnitMeters, 1609.344);
      expect(run.splits.where((s) => s.distanceMeters == 1609.344), hasLength(3));
    });
  });

  group('rejected with a clear reason', () {
    test('no timestamps', () => expect(() => import(fixture('no_timestamps.gpx')), fails(GpxError.noTimestamps)));
    test('too few points', () => expect(() => import(fixture('too_few_points.gpx')), fails(GpxError.tooFewPoints)));
    test('not XML', () => expect(() => import(fixture('garbage.gpx')), fails(GpxError.notGpx)));
    test('XML but not GPX', () => expect(() => import(fixture('not_gpx.kml')), fails(GpxError.notGpx)));
    test('an empty GPX', () {
      final empty = utf8.encode('<?xml version="1.0"?><gpx version="1.1"></gpx>');
      expect(() => import(Uint8List.fromList(empty)), fails(GpxError.tooFewPoints));
    });
    test('over 10 MB, before parsing anything', () {
      final huge = Uint8List(GpxImport.maxBytes + 1);
      expect(() => import(huge), fails(GpxError.tooLarge));
    });
  });

  group('the GPS filtering of live runs applies', () {
    String gpx(List<(double, double, int)> points) => [
          '<?xml version="1.0"?><gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>',
          for (final (lat, lon, s) in points)
            '<trkpt lat="$lat" lon="$lon"><time>${DateTime.utc(2026, 11, 8, 7).add(Duration(seconds: s)).toIso8601String()}</time></trkpt>',
          '</trkseg></trk></gpx>',
        ].join();

    test('jitter under 3 m adds nothing; points going back in time are dropped', () {
      final points = [
        for (var i = 0; i < 20; i++) (15.0 + (i.isEven ? 0 : 0.00001), 73.5, i * 5), // ~1 m wobble
        (15.01, 73.5, 50), // back in time: dropped
      ];
      final run = import(Uint8List.fromList(utf8.encode(gpx(points))));
      expect(run.distanceMeters, 0);
      expect(run.durationSeconds, 95);
    });
  });

  group('export', () {
    // A 5 km route due north, one point every 12.5 m.
    final route = [for (var i = 0; i <= 400; i++) LatLng(15 + i * 12.5 / 111195, 73.5)];
    final old = ActivityModel(
      id: 'old',
      type: 'run',
      startTime: DateTime(2026, 11, 8, 7),
      endTime: DateTime(2026, 11, 8, 7, 30),
      distanceMeters: 5000,
      durationSeconds: 1800,
      avgPace: 6,
      caloriesEstimate: 320,
      routePoints: route,
    );

    test('GPX 1.1 with every point; older runs say their times are estimated', () {
      final text = gpxFor(old);
      expect(text, contains('version="1.1"'));
      expect(text, contains('http://www.topografix.com/GPX/1/1'));
      expect(RegExp('<trkpt ').allMatches(text), hasLength(401));
      expect(text, contains(gpxEstimatedTimesNote));
      // UTC in the file, so the date depends on the machine's time zone.
      expect(text, contains('<time>2026-11-0'));
      expect(text, contains('Z</time>'));
      expect(text, isNot(contains('<ele>')));
    });

    test('round trip: export, import, same distance within 1%', () {
      final back = import(Uint8List.fromList(utf8.encode(gpxFor(old))));
      expect(back.distanceMeters, closeTo(old.distanceMeters, old.distanceMeters * 0.01));
      expect(back.durationSeconds, closeTo(1800, 2));
      expect(back.startTime.isAtSameMomentAs(old.startTime), isTrue);
    });

    test('runs with samples carry real times and elevation, without the note', () {
      final recorded = syntheticRun([leg(1800, 10)], altitude: (t) => 30 + t / 100);
      final withRoute = ActivityModel(
        id: recorded.id,
        type: recorded.type,
        startTime: recorded.startTime,
        endTime: recorded.endTime,
        distanceMeters: recorded.distanceMeters,
        durationSeconds: recorded.durationSeconds,
        avgPace: recorded.avgPace,
        caloriesEstimate: recorded.caloriesEstimate,
        routePoints: [for (var i = 0; i <= 400; i++) LatLng(15 + i * recorded.distanceMeters / 400 / 111195, 73.5)],
        samples: recorded.samples,
      );
      final text = gpxFor(withRoute);
      expect(text, isNot(contains(gpxEstimatedTimesNote)));
      expect(RegExp('<ele>').allMatches(text), hasLength(401));
      final back = import(Uint8List.fromList(utf8.encode(text)));
      expect(back.distanceMeters, closeTo(withRoute.distanceMeters, withRoute.distanceMeters * 0.01));
      expect(back.elevationGainMeters, greaterThan(10));
    });
  });

  group('duplicates', () {
    final existing = [oldRun(id: 'a', start: DateTime(2026, 11, 8, 7), meters: 5000, seconds: 1800)];
    ActivityModel at(DateTime t) => oldRun(id: 'new', start: t, meters: 5000, seconds: 1800);

    test('a run starting within a minute of an existing one', () {
      expect(GpxImport.duplicateOf(at(DateTime(2026, 11, 8, 7, 0, 40)), existing)?.id, 'a');
      expect(GpxImport.duplicateOf(at(DateTime(2026, 11, 8, 6, 59, 1)), existing)?.id, 'a');
      expect(GpxImport.duplicateOf(at(DateTime(2026, 11, 8, 7, 1, 1)), existing), isNull);
    });
  });

  group('calories', () {
    test('the shared formula matches the live one (ACSM × Mifflin-St Jeor)', () {
      // 70 kg, 170 cm, 25, male: BMR 1642.5. 10 km/h running: 10.53 METs.
      expect(activityCalories(speedKmH: 10, seconds: 60, body: const BodyProfile()), closeTo(12.0, 0.01));
      expect(activityCalories(speedKmH: 0, seconds: 60, body: const BodyProfile()), 0);
      expect(const BodyProfile(gender: 'Female').bmr, 1642.5 - 166);
    });
  });
}
