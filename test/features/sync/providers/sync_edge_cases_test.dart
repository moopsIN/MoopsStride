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
