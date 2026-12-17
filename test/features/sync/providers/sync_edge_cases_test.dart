import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/run_samples.dart';

void main() {
  late FakeFirebaseFirestore cloud;
  late SyncEngine engine;
  late SharedPreferences prefs;

  final user = MockFirebaseAuth(mockUser: MockUser(uid: 'u'), signedIn: true);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDatabase.pathOverride = inMemoryDatabasePath;
  });

  setUp(() async {
    final db = await LocalDatabase.instance.database;
    await db.delete('activities');
    await db.delete('user_profile');
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    cloud = FakeFirebaseFirestore();
    engine = SyncEngine(auth: user, firestore: cloud, prefs: prefs);
  });

  CollectionReference<Map<String, dynamic>> runs() => cloud.collection('users').doc('u').collection('activities');

  Map<String, dynamic> cloudRun(String id, int updatedAt, {int deleted = 0}) => deleted == 1
      ? {'id': id, 'deleted': 1, 'updated_at': updatedAt}
      : {
          'id': id,
          'type': 'run',
          'start_time': 1700000000000,
          'end_time': 1700000600000,
          'distance_meters': 1000.0,
          'duration_seconds': 600,
          'avg_pace': 6.0,
          'calories_estimate': 50.0,
          'route_polyline': '[]',
          'updated_at': updatedAt,
        };

  Future<List<String>> localIds() async => [
        for (final r in await (await LocalDatabase.instance.database).query('activities', orderBy: 'id'))
          r['id'] as String,
      ];

  group('route size', () {
    test('a route too big for a Firestore doc is thinned on upload, kept whole locally', () async {
      // ~60k points ≈ 1.3 MB of JSON.
      final points = [for (var i = 0; i < 60000; i++) LatLng(22.7 + i * 1e-5, 75.8 + i * 1e-5)];
      final run = ActivityModel(
        id: 'ultra',
        type: 'run',
        startTime: DateTime(2026, 12, 1),
        endTime: DateTime(2026, 12, 1, 6),
        distanceMeters: 80000,
        durationSeconds: 21600,
        avgPace: 4.5,
        caloriesEstimate: 5000,
        routePoints: points,
      );
      await LocalDatabase.instance.insertActivity(run.toMap());

      expect(await engine.syncUnsyncedActivities(), isTrue);

      final doc = (await runs().doc('ultra').get()).data()!;
      final cloudRoute = doc['route_polyline'] as String;
      expect(cloudRoute.length, lessThanOrEqualTo(SyncEngine.maxCloudRouteChars));
      final thinned = decodeRoute(cloudRoute);
      expect(thinned.first, points.first);
      expect(thinned.last, points.last, reason: 'the finish must survive thinning');
      expect(thinned.length, greaterThan(1000));

      final local = await LocalDatabase.instance.getActivity('ultra');
      expect(decodeRoute(local!['route_polyline']), hasLength(60000));
    });

    test('normal routes upload unchanged', () async {
      final points = [for (var i = 0; i < 500; i++) LatLng(22.7 + i * 1e-4, 75.8)];
      final run = ActivityModel(
        id: 'normal',
        type: 'run',
        startTime: DateTime(2026, 12, 1),
        endTime: DateTime(2026, 12, 1, 0, 30),
        distanceMeters: 5000,
        durationSeconds: 1800,
        avgPace: 6,
        caloriesEstimate: 300,
        routePoints: points,
      );
      await LocalDatabase.instance.insertActivity(run.toMap());
      await engine.syncUnsyncedActivities();
      final doc = (await runs().doc('normal').get()).data()!;
      expect(doc['route_polyline'], encodeRoute(points));
      expect(doc.containsKey('synced'), isFalse);
    });
  });

  group('samples and elevation gain (1.2)', () {
    /// Already rounded as stored, so values compare equal after a round trip.
    RunSamples samples(int count, {List<int> segmentStarts = const []}) => RunSamples.decode(RunSamples([
          for (var i = 0; i < count; i++)
            RunSample(t: i * 5, d: i * 13.9, kcal: i * 0.6, alt: 300 + (i % 50) * 0.3, steps: i * 14),
        ], segmentStarts: segmentStarts).encode())!;

    ActivityModel run(String id, {RunSamples? s, double? gain, List<LatLng> route = const []}) => ActivityModel(
          id: id,
          type: 'run',
          startTime: DateTime(2026, 12, 1),
          endTime: DateTime(2026, 12, 1, 1),
          distanceMeters: 10000,
          durationSeconds: 3600,
          avgPace: 6,
          caloriesEstimate: 600,
          routePoints: route,
          samples: s,
          elevationGainMeters: gain,
        );

    test('go up with the run and come back down on another device', () async {
      final s = samples(720, segmentStarts: [300]);
      await LocalDatabase.instance.insertActivity(run('r1', s: s, gain: 37.5).toMap());
      expect(await engine.syncUnsyncedActivities(), isTrue);

      final doc = (await runs().doc('r1').get()).data()!;
      expect(doc['samples'], s.encode(), reason: 'an hour fits without thinning');
      expect(doc['elevation_gain'], 37.5);

      await (await LocalDatabase.instance.database).delete('activities');
      await engine.pullFromCloud('u');
      final back = ActivityModel.fromMap((await LocalDatabase.instance.getActivity('r1'))!);
      expect(back.samples!.samples, s.samples);
      expect(back.samples!.segmentStarts, [300]);
      expect(back.elevationGainMeters, 37.5);
    });

    test('samples too big for the cloud are thinned, route and samples fit one doc together', () async {
      final s = samples(20000); // ~28 hours, ~700k chars
      final route = [for (var i = 0; i < 40000; i++) LatLng(22.7 + i * 1e-5, 75.8 + i * 1e-5)];
      expect(s.encode().length, greaterThan(SyncEngine.maxCloudSamplesChars));
      await LocalDatabase.instance.insertActivity(run('long', s: s, route: route).toMap());

      expect(await engine.syncUnsyncedActivities(), isTrue);

      final doc = (await runs().doc('long').get()).data()!;
      final cloudSamples = doc['samples'] as String;
      final cloudRoute = doc['route_polyline'] as String;
      expect(cloudSamples.length, lessThanOrEqualTo(SyncEngine.maxCloudSamplesChars));
      expect(cloudSamples.length + cloudRoute.length,
          lessThanOrEqualTo(SyncEngine.maxCloudRouteAndSamplesChars));
      final thinned = RunSamples.decode(cloudSamples)!;
      expect(thinned.samples.first, s.samples.first);
      expect(thinned.samples.last, s.samples.last, reason: 'the totals must survive thinning');
      expect(decodeRoute(cloudRoute).last, route.last);

      final local = ActivityModel.fromMap((await LocalDatabase.instance.getActivity('long'))!);
      expect(local.samples!.length, 20000, reason: 'the recording device keeps everything');
    });

    test('best efforts stay on the device, and are worked out again on pull', () async {
      final s = samples(720);
      await LocalDatabase.instance.insertActivity(run('e1', s: s).toMap());
      expect(await engine.syncUnsyncedActivities(), isTrue);
      final doc = (await runs().doc('e1').get()).data()!;
      expect(doc.containsKey('best_efforts'), isFalse);

      await (await LocalDatabase.instance.database).delete('activities');
      await engine.pullFromCloud('u');
      final row = (await LocalDatabase.instance.getActivitySummaries()).single;
      expect(row['best_efforts'], isNotNull);
      expect(ActivityModel.fromMap(row).bestEfforts!.seconds[5000], isNotNull);
    });

    test('thinning a long route keeps the pause breaks pointing at the right points', () async {
      final route = [for (var i = 0; i < 60000; i++) LatLng(22.7 + i * 1e-5, 75.8 + i * 1e-5)];
      final s = samples(720).withRouteBreaks([30001, 45000]);
      await LocalDatabase.instance.insertActivity(run('b1', s: s, route: route).toMap());
      expect(await engine.syncUnsyncedActivities(), isTrue);
      final doc = (await runs().doc('b1').get()).data()!;
      final cloudRoute = decodeRoute(doc['route_polyline']);
      final cloudBreaks = RunSamples.decode(doc['samples'])!.routeBreaks;
      expect(cloudRoute.length, lessThan(60000));
      expect(cloudBreaks, hasLength(2));
      // Positions go through 6-decimal encoding, so compare loosely.
      void same(LatLng a, LatLng b) => expect(a.latitude, closeTo(b.latitude, 1e-6));
      same(cloudRoute[cloudBreaks[0]], route[30001]);
      same(cloudRoute[cloudBreaks[0] - 1], route[30000]);
      same(cloudRoute[cloudBreaks[1]], route[45000]);
    });

    test('pulls coerce numbers and drop samples of the wrong type', () async {
      await runs().doc('a').set({...cloudRun('a', 10), 'samples': 42, 'elevation_gain': 40});
      await runs().doc('b').set(cloudRun('b', 10)); // pushed by 1.0.x
      await engine.pullFromCloud('u');

      final a = ActivityModel.fromMap((await LocalDatabase.instance.getActivity('a'))!);
      expect(a.samples, isNull);
      expect(a.elevationGainMeters, 40.0);
      final b = ActivityModel.fromMap((await LocalDatabase.instance.getActivity('b'))!);
      expect(b.samples, isNull);
      expect(b.elevationGainMeters, isNull);
    });
  });

  group('weekly goal (1.2)', () {
    DocumentReference<Map<String, dynamic>> userDoc() => cloud.collection('users').doc('u');
    Future<Object?> localGoal() async => (await LocalDatabase.instance.getUserProfile())?['weekly_goal_m'];

    test('is pushed with the profile', () async {
      await LocalDatabase.instance.updateUserProfile({'goal': 'Endurance', 'weekly_goal_m': 10000.0});
      expect(await engine.syncUnsyncedActivities(), isTrue);
      expect((await userDoc().get()).data()!['profile']['weekly_goal_m'], 10000.0);
    });

    test('a newer cloud profile brings its goal; an int reads as metres', () async {
      await userDoc().set({
        'profile': {'goal': '5K', 'weekly_goal_m': 15000, 'updated_at': 5},
      });
      await engine.pullFromCloud('u');
      expect(await localGoal(), 15000.0);
    });

    test('a cloud profile without the field (never set) keeps the local goal', () async {
      await LocalDatabase.instance
          .updateUserProfile({'goal': 'old', 'weekly_goal_m': 5000.0, 'updated_at': 1, 'synced': 1});
      await userDoc().set({
        'profile': {'goal': 'new', 'updated_at': 2},
      });
      await engine.pullFromCloud('u');
      expect((await LocalDatabase.instance.getUserProfile())?['goal'], 'new');
      expect(await localGoal(), 5000.0);
    });

    test('a goal cleared on another device is cleared here; junk reads as none', () async {
      await LocalDatabase.instance
          .updateUserProfile({'weekly_goal_m': 5000.0, 'updated_at': 1, 'synced': 1});
      await userDoc().set({
        'profile': {'weekly_goal_m': null, 'updated_at': 2},
      });
      await engine.pullFromCloud('u');
      expect(await localGoal(), isNull);

      await userDoc().set({
        'profile': {'weekly_goal_m': 'lots', 'updated_at': 3},
      });
      await engine.pullFromCloud('u');
      expect(await localGoal(), isNull);
    });
  });

  group('tombstones', () {
    test('a full pull deletes cloud tombstones older than the TTL and keeps recent ones', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final old = now - SyncEngine.tombstoneTtl.inMilliseconds - 1000;
      await cloud.collection('users').doc('u').set({'profile': {'updated_at': 1}});
      await runs().doc('gone-long-ago').set(cloudRun('gone-long-ago', old, deleted: 1));
      await runs().doc('gone-yesterday').set(cloudRun('gone-yesterday', now - 86400000, deleted: 1));

      await engine.pullFromCloud('u');

      expect((await runs().doc('gone-long-ago').get()).exists, isFalse);
      expect((await runs().doc('gone-yesterday').get()).exists, isTrue);
    });

    test('a cloud tombstone removes the local copy, unless it has unsynced edits', () async {
      await cloud.collection('users').doc('u').set({'profile': {'updated_at': 1}});
      final db = await LocalDatabase.instance.database;
      await db.insert('activities', {...cloudRun('a', 5), 'synced': 1, 'deleted': 0});
      await db.insert('activities', {...cloudRun('b', 5), 'synced': 0, 'deleted': 0});
      await runs().doc('a').set(cloudRun('a', 10, deleted: 1));
      await runs().doc('b').set(cloudRun('b', 10, deleted: 1));

      await engine.pullFromCloud('u');

      expect(await localIds(), ['b']);
    });
  });

  group('incremental pulls', () {
    test('resetSyncState makes the next automatic sync a full one', () async {
      await cloud.collection('users').doc('u').set({'profile': {'goal': 'x', 'updated_at': 1}});
      await runs().doc('r1').set(cloudRun('r1', 1700000600000));
      expect(await engine.fullSync(force: true), isTrue);
      expect(await localIds(), ['r1']);

      await runs().doc('r1').delete(); // wiped elsewhere, no tombstone
      await engine.resetSyncState();
      expect(prefs.getKeys().where((k) => k.startsWith('sync_state_')), isEmpty);

      expect(await engine.fullSync(), isTrue);
      expect(await localIds(), isEmpty);
    });

    test('the pull cursor survives an app restart', () async {
      await cloud.collection('users').doc('u').set({'profile': {'updated_at': 1}});
      await runs().doc('r1').set(cloudRun('r1', 1700000600000));
      await engine.fullSync(force: true);

      final restarted = SyncEngine(auth: user, firestore: cloud, prefs: prefs);
      await runs().doc('r1').delete();
      // Incremental: an untombstoned remote delete isn't noticed yet...
      expect(await restarted.fullSync(), isTrue);
      expect(await localIds(), ['r1']);
      // ...until a forced (full) sync.
      expect(await restarted.fullSync(force: true), isTrue);
      expect(await localIds(), isEmpty);
    });

    test('a missing account doc forces a full pull even inside the interval', () async {
      await cloud.collection('users').doc('u').set({'profile': {'updated_at': 1}});
      await runs().doc('r1').set(cloudRun('r1', 1700000600000));
      await engine.fullSync(force: true);

      // "Start fresh" on another device: everything deleted outright.
      await runs().doc('r1').delete();
      await cloud.collection('users').doc('u').delete();
      await engine.resetThrottleForTest();

      expect(await engine.fullSync(), isTrue);
      expect(await localIds(), isEmpty);
    });

    test('signed out: nothing syncs', () async {
      final signedOut = SyncEngine(auth: MockFirebaseAuth(), firestore: cloud, prefs: prefs);
      expect(await signedOut.fullSync(force: true), isFalse);
      expect(await signedOut.syncUnsyncedActivities(), isFalse);
    });
  });

  group('profile conflicts', () {
    test('equal timestamps: the local edit is pushed', () async {
      await LocalDatabase.instance.updateUserProfile({'goal': 'local', 'updated_at': 100, 'synced': 0});
      await cloud.collection('users').doc('u').set({'profile': {'goal': 'cloud', 'updated_at': 100}});
      expect(await engine.syncUnsyncedActivities(), isTrue);
      expect((await cloud.collection('users').doc('u').get()).data()!['profile']['goal'], 'local');
    });

    test('a newer local edit overwrites an older cloud profile', () async {
      await LocalDatabase.instance.updateUserProfile({'goal': 'local', 'updated_at': 300, 'synced': 0});
      await cloud.collection('users').doc('u').set({'profile': {'goal': 'cloud', 'updated_at': 200}});
      await engine.syncUnsyncedActivities();
      expect((await cloud.collection('users').doc('u').get()).data()!['profile']['goal'], 'local');
      expect((await LocalDatabase.instance.getUserProfile())!['synced'], 1);
    });

    test('cloud profile with junk types does not crash the merge', () async {
      await cloud.collection('users').doc('u').set({
        'profile': {'goal': 42, 'age': 'thirty', 'weight': null, 'height': 180, 'updated_at': 5},
      });
      await engine.pullFromCloud('u');
      final p = (await LocalDatabase.instance.getUserProfile())!;
      expect(p['goal'], '');
      expect(p['age'], 25);
      expect(p['weight'], 70.0);
      expect(p['height'], 180.0);
    });
  });
}
