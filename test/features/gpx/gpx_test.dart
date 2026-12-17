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
import 'package:stride/features/tracking/models/run_samples.dart';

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

    test('a new track segment is a pause, however short', () {
      final run = import(fixture('multi_segment.gpx'));
      expect(run.durationSeconds, 360 + 360, reason: 'the 30 s between segments is paused time');
      expect(run.distanceMeters, closeTo(2000, 10));
      expect(run.samples!.pausedBefore, [30]);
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

  group('not a run?', () {
    String track(String? type, double metersPerPoint) => [
          '<?xml version="1.0"?><gpx version="1.1"><trk>',
          if (type != null) '<type>$type</type>',
          '<trkseg>',
          for (var i = 0; i < 60; i++)
            '<trkpt lat="${15 + i * metersPerPoint / 111195}" lon="73.5">'
                '<time>${DateTime.utc(2026, 11, 8, 7).add(Duration(seconds: i * 5)).toIso8601String()}</time></trkpt>',
          '</trkseg></trk></gpx>',
        ].join();
    GpxImportResult read(String gpx) => GpxImport.read(Uint8List.fromList(utf8.encode(gpx)),
        body: const BodyProfile(), splitUnitMeters: 1000, id: 'x');

    test('a declared ride is flagged; runs, walks and hikes are not', () {
      expect(read(track('cycling', 14)).notOnFoot, isTrue);
      expect(read(track('Ride', 14)).notOnFoot, isTrue);
      expect(read(track('running', 14)).suspicious, isFalse);
      expect(read(track('Trail Running', 14)).suspicious, isFalse);
      expect(read(track('hiking', 6)).suspicious, isFalse);
      expect(read(track('9', 14)).suspicious, isFalse, reason: "Strava's number for a run");
      expect(read(track(null, 14)).suspicious, isFalse);
    });

    test('an average over 20 km/h is flagged whatever the file says', () {
      final fast = read(track('running', 35)); // 25 km/h
      expect(fast.tooFast, isTrue);
      expect(fast.suspicious, isTrue);
    });

    test('a single GPS jump is skipped; its time still counts', () {
      final points = [
        for (var i = 0; i < 30; i++) (i == 15 ? 15.01 : 15 + i * 14 / 111195, i * 5), // 1.1 km jump at 75 s
      ];
      final gpx = [
        '<?xml version="1.0"?><gpx version="1.1"><trk><trkseg>',
        for (final (lat, t) in points)
          '<trkpt lat="$lat" lon="73.5"><time>${DateTime.utc(2026, 11, 8, 7).add(Duration(seconds: t)).toIso8601String()}</time></trkpt>',
        '</trkseg></trk></gpx>',
      ].join();
      final run = read(gpx).run;
      expect(run.distanceMeters, closeTo(29 * 14, 20));
      expect(run.durationSeconds, 145);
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

  group('pauses survive export and import', () {
    test('a manual pause: own segment, clock time kept, the jump not counted', () {
      // 1 km, a 3-minute pause during which the runner moved 400 m, 1 km more.
      final first = syntheticRun([leg(360, 10)], start: DateTime(2026, 11, 8, 7));
      final route = <LatLng>[
        for (var i = 0; i <= 80; i++) LatLng(15 + i * 12.5 / 111195, 73.5),
        for (var i = 0; i <= 80; i++) LatLng(15 + (1400 + i * 12.5) / 111195, 73.5),
      ];
      final s = first.samples!.samples;
      final samples = RunSamples(
        [...s, for (final x in s.skip(1)) RunSample(t: 360 + x.t, d: 1000 + x.d, kcal: x.kcal * 2)],
        segmentStarts: [s.length],
        pausedBefore: [180],
        routeBreaks: [81],
      );
      final run = ActivityModel(
        id: 'paused',
        type: 'run',
        startTime: DateTime(2026, 11, 8, 7),
        endTime: DateTime(2026, 11, 8, 7, 15),
        distanceMeters: 2000,
        durationSeconds: 720,
        avgPace: 6,
        caloriesEstimate: 120,
        routePoints: route,
        samples: samples,
      );
      final text = gpxFor(run);
      expect(RegExp('<trkseg>').allMatches(text), hasLength(2));
      final back = import(Uint8List.fromList(utf8.encode(text)));
      expect(back.distanceMeters, closeTo(2000, 20));
      expect(back.durationSeconds, closeTo(720, 2));
      expect(back.endTime.difference(back.startTime).inSeconds, closeTo(900, 2));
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
