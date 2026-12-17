import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

/// The schema 1.0.x ships (v7). Kept verbatim so the upgrade is tested
/// against what's really on people's phones.
Future<void> _createV7(Database db, int version) async {
  await db.execute('''
CREATE TABLE activities (
  id TEXT PRIMARY KEY,
  type TEXT NOT NULL,
  start_time INTEGER NOT NULL,
  end_time INTEGER NOT NULL,
  distance_meters REAL NOT NULL,
  duration_seconds INTEGER NOT NULL,
  avg_pace REAL NOT NULL,
  calories_estimate REAL NOT NULL,
  route_polyline TEXT,
  synced INTEGER NOT NULL DEFAULT 0,
  steps INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL DEFAULT 0,
  deleted INTEGER NOT NULL DEFAULT 0,
  splits TEXT
)
''');
  await db.execute('''
CREATE TABLE user_profile (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  goal TEXT,
  experience_level TEXT,
  gender TEXT,
  age INTEGER,
  height REAL,
  weight REAL,
  activity_level TEXT,
  units_preference TEXT,
  updated_at INTEGER NOT NULL DEFAULT 0,
  synced INTEGER NOT NULL DEFAULT 0
)
''');
}

void main() {
  late Directory dir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() => dir = Directory.systemTemp.createTempSync('stride_migration'));
  tearDown(() async {
    await LocalDatabase.instance.close();
    LocalDatabase.pathOverride = null;
    dir.deleteSync(recursive: true);
  });

  test('a 1.0.x database upgrades to v8 with its runs and profile intact', () async {
    final path = join(dir.path, 'stride.db');
    final v7 = await databaseFactoryFfi.openDatabase(path,
        options: OpenDatabaseOptions(version: 7, onCreate: _createV7));
    await v7.insert('activities', {
      'id': 'old',
      'type': 'run',
      'start_time': 1761200000000,
      'end_time': 1761201800000,
      'distance_meters': 5000.0,
      'duration_seconds': 1800,
      'avg_pace': 6.0,
      'calories_estimate': 300.0,
      'route_polyline': '[[22.71,75.85],[22.72,75.86]]',
      'synced': 1,
      'splits': '{"unit":1000.0,"splits":[[1000.0,360]]}',
    });
    await v7.insert('user_profile', {'goal': 'Endurance', 'weight': 64.0, 'synced': 1});
    await v7.close();

    LocalDatabase.pathOverride = path;
    final db = await LocalDatabase.instance.database;
    expect(await db.getVersion(), 8);

    Future<Set<String>> columns(String table) async =>
        (await db.rawQuery('PRAGMA table_info($table)')).map((c) => c['name'] as String).toSet();
    expect(await columns('activities'), containsAll(['samples', 'elevation_gain', 'best_efforts']));
    expect(await columns('user_profile'), contains('weekly_goal_m'));

    // Old runs read as runs without samples; nothing else changes.
    final old = ActivityModel.fromMap((await LocalDatabase.instance.getActivity('old'))!);
    expect(old.distanceMeters, 5000);
    expect(old.splits.single.durationSeconds, 360);
    expect(old.samples, isNull);
    expect(old.elevationGainMeters, isNull);

    final summary = (await LocalDatabase.instance.getActivitySummaries()).single;
    expect(summary.containsKey('samples'), isFalse, reason: 'summaries skip the big columns');
    expect(summary.containsKey('elevation_gain'), isTrue);

    final profile = (await LocalDatabase.instance.getUserProfile())!;
    expect(profile['goal'], 'Endurance');
    expect(profile['weekly_goal_m'], isNull);
    expect(profile['synced'], 1, reason: 'the upgrade alone mustn\'t trigger a profile push');
  });
}
