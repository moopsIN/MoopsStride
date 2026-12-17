import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/auth/providers/auth_provider.dart';
import 'package:stride/features/progress/providers/progress_provider.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:stride/features/tracking/models/activity_model.dart';
import 'package:stride/features/tracking/models/best_efforts.dart';
import 'package:stride/features/tracking/models/run_samples.dart';

enum _PushResult { ok, failed, timedOut }

/// Whether an account already has data in the cloud. [unknown] means the
/// server couldn't be reached; callers must not treat it as [empty].
enum CloudDataStatus { exists, empty, unknown }

/// Thrown when the cloud can't be read, so callers can tell the user instead
/// of silently carrying on with partial data.
enum SyncError {
  /// The cloud couldn't be read (offline, timeout, server error).
  unreachable,

  /// Deleting cloud data stopped partway.
  wipeFailed,
}

class SyncException implements Exception {
  final SyncError error;
  SyncException(this.error);
  @override
  String toString() => 'SyncException(${error.name})';
}

class SyncEngine {
  /// Firestore rejects batches over 500 operations; stay well under it.
  static const int batchLimit = 400;

  /// On mobile, a Firestore commit only completes once the server acknowledges
  /// it, so offline it would wait forever. The write stays queued in
  /// Firestore's local cache either way; we just stop waiting for it.
  static const Duration commitTimeout = Duration(seconds: 20);

  /// Local columns a cloud activity doc may populate.
  static const _activityColumns = {
    'id', 'type', 'start_time', 'end_time', 'distance_meters', 'duration_seconds',
    'avg_pace', 'calories_estimate', 'route_polyline', 'steps', 'updated_at', 'splits',
    'samples', 'elevation_gain',
  };

  /// Reads that must reflect the server; Firestore's offline cache would
  /// otherwise answer "no data" on a fresh device.
  static const _fromServer = GetOptions(source: Source.server);

  /// Automatic syncs only download runs changed since the last pull. A
  /// full download (which also notices runs wiped from another device) runs
  /// at most this often, plus on every forced sync (sign-in, "Sync now").
  static const Duration fullPullInterval = Duration(hours: 24);

  /// `updated_at` is stamped by each device's own clock; re-read a margin
  /// before the cursor so small clock differences don't skip changes.
  static const int _cursorOverlapMs = 10 * 60 * 1000;

  /// Cloud tombstones older than this are deleted. Devices that haven't
  /// synced for longer get a full pull, which drops the run anyway.
  static const Duration tombstoneTtl = Duration(days: 30);

  /// Firestore docs are capped at 1 MiB; routes longer than this are thinned
  /// before upload (the full route stays on the recording device).
  static const int maxCloudRouteChars = 800000;

  /// Samples longer than this (roughly a 10-hour run) are thinned the same
  /// way. Must stay under the rules' limit on `samples`.
  static const int maxCloudSamplesChars = 250000;

  /// Route and samples together stay under this, leaving room for the rest
  /// of the run within the 1 MiB doc limit.
  static const int maxCloudRouteAndSamplesChars = 900000;

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;
  final SharedPreferences? _prefs;
  final Map<String, int> _memoryState = {};

  /// Called after a pull changes local data, so UI can reload.
  void Function()? onLocalDataChanged;

  /// Push and pull run one at a time; interleaving them could let a pull drop
  /// a row a concurrent push had just marked synced.
  Future<void> _tail = Future.value();

  SyncEngine({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    SharedPreferences? prefs,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _firestore = firestore ?? FirebaseFirestore.instance,
        // ignore: prefer_initializing_formals
        _prefs = prefs;

  static const _statePrefix = 'sync_state_';
  String _cursorKey(String uid) => '${_statePrefix}cursor_$uid';
  String _fullAtKey(String uid) => '${_statePrefix}full_at_$uid';

  int? _readState(String key) => _prefs?.getInt(key) ?? _memoryState[key];

  void _writeState(String key, int value) {
    _memoryState[key] = value;
    _prefs?.setInt(key, value);
  }

  /// Forgets pull cursors, so the next sync downloads everything. Call when
  /// the local database is cleared (sign-out, account deletion).
  Future<void> resetSyncState() async {
    _memoryState.clear();
    _lastFullSync = null;
    final prefs = _prefs;
    if (prefs == null) return;
    for (final key in prefs.getKeys().where((k) => k.startsWith(_statePrefix)).toList()) {
      await prefs.remove(key);
    }
  }

  /// Synced profile fields, stored under `profile` on `users/{uid}`.
  static const _profileFields = [
    'goal', 'experience_level', 'gender', 'age', 'height', 'weight',
    'activity_level', 'units_preference', 'weekly_goal_m', 'updated_at',
  ];

  DocumentReference<Map<String, dynamic>> _userRef(String uid) =>
      _firestore.collection('users').doc(uid);

  CollectionReference<Map<String, dynamic>> _activitiesRef(String uid) =>
      _firestore.collection('users').doc(uid).collection('activities');

  Future<T> _exclusive<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Minimum gap between automatic (non-forced) full syncs. A pull reads every
  /// activity doc, so app resumes shouldn't each trigger one.
  static const Duration autoSyncInterval = Duration(minutes: 10);
  DateTime? _lastFullSync;

  @visibleForTesting
  Future<void> resetThrottleForTest() async => _lastFullSync = null;

  /// Pushes local changes, then pulls the cloud's. Returns true if both
  /// completed fully. Unless [force], skips if one ran recently.
  Future<bool> fullSync({bool force = false}) async {
    final user = _auth.currentUser;
    if (user == null) return false;
    final last = _lastFullSync;
    if (!force && last != null && DateTime.now().difference(last) < autoSyncInterval) {
      return syncUnsyncedActivities();
    }
    // Claimed up front so overlapping resumes don't each start a sync;
    // released on failure so the next attempt isn't throttled.
    _lastFullSync = DateTime.now();
    final pushed = await syncUnsyncedActivities();
    try {
      await _exclusive(() => _pull(user.uid, incremental: !force));
      return pushed;
    } catch (e) {
      debugPrint('Pull failed: $e');
      _lastFullSync = last;
      return false;
    }
  }

  /// Pushes every local change (activities and profile). Returns true only if
  /// all of them reached the server.
  Future<bool> syncUnsyncedActivities() => _exclusive(_push);

  Future<bool> _push() async {
    final user = _auth.currentUser;
    if (user == null) return false; // Must be logged in to sync

    try {
      final db = await LocalDatabase.instance.database;
      final unsynced = await db.query(
        'activities',
        where: 'synced = ?',
        whereArgs: [0],
      );

      final profilePush = await _pushProfile(db, user.uid);
      if (profilePush == _PushResult.timedOut) return false;
      var allPushed = profilePush == _PushResult.ok;

      final ref = _activitiesRef(user.uid);

      for (var i = 0; i < unsynced.length; i += batchLimit) {
        final chunk = unsynced.sublist(i, min(i + batchLimit, unsynced.length));

        final result = await _pushRows(ref, chunk);
        if (result == _PushResult.ok) {
          await _markSynced(db, chunk);
          continue;
        }
        if (result == _PushResult.timedOut) return false; // Offline; retry later.

        // The batch was rejected. Push rows one by one so a single bad record
        // (e.g. a route over Firestore's 1 MiB doc limit) can't block the rest.
        for (final row in chunk) {
          final single = await _pushRows(ref, [row]);
          if (single == _PushResult.ok) {
            await _markSynced(db, [row]);
          } else {
            allPushed = false;
            if (single == _PushResult.timedOut) return false;
            debugPrint('Sync skipped activity ${row['id']}');
          }
        }
      }

      return allPushed;
    } catch (e) {
      // Sync failed (offline, permission denied, etc). Will retry later.
      debugPrint('Sync failed: $e');
      return false;
    }
  }

  Future<_PushResult> _pushProfile(Database db, String uid) async {
    final rows = await db.query('user_profile', where: 'synced = 0', limit: 1);
    if (rows.isEmpty) return _PushResult.ok;
    final local = rows.first;
    try {
      // Another device may have saved a newer profile since this edit was
      // made offline; keep the newer one instead of blindly overwriting.
      final remote = await _userRef(uid).get(_fromServer).timeout(commitTimeout);
      final remoteProfile = remote.data()?['profile'];
      final remoteAt = remoteProfile is Map ? (remoteProfile['updated_at'] as num?)?.toInt() ?? 0 : 0;
      if (remoteAt > ((local['updated_at'] as int?) ?? 0)) {
        await _mergeProfile(db, remoteProfile);
        onLocalDataChanged?.call();
        return _PushResult.ok;
      }
      await _userRef(uid).set({
        'profile': {for (final k in _profileFields) k: local[k]},
      }, SetOptions(merge: true)).timeout(commitTimeout);
    } on TimeoutException {
      return _PushResult.timedOut;
    } catch (e) {
      debugPrint('Profile push failed: $e');
      return _PushResult.failed;
    }
    await db.update('user_profile', {'synced': 1},
        where: 'id = ? AND updated_at = ?', whereArgs: [local['id'], local['updated_at']]);
    return _PushResult.ok;
  }

  Future<_PushResult> _pushRows(
    CollectionReference<Map<String, dynamic>> ref,
    List<Map<String, dynamic>> rows,
  ) async {
    final batch = _firestore.batch();
    for (final row in rows) {
      final doc = ref.doc(row['id'] as String);
      if (row['deleted'] == 1) {
        // Overwrite (no merge) so the route and stats are erased from the cloud,
        // leaving only the tombstone other devices need to drop their copy.
        batch.set(doc, {'id': row['id'], 'deleted': 1, 'updated_at': row['updated_at']});
      } else {
        batch.set(doc, _toCloud(row), SetOptions(merge: true));
      }
    }
    try {
      await batch.commit().timeout(commitTimeout);
      return _PushResult.ok;
    } on TimeoutException {
      return _PushResult.timedOut;
    } catch (e) {
      debugPrint('Sync push failed: $e');
      return _PushResult.failed;
    }
  }

  /// Matches on `updated_at` so a row changed locally while its push was in
  /// flight stays unsynced. Pushed tombstones have done their job and are purged.
  Future<void> _markSynced(Database db, List<Map<String, dynamic>> rows) async {
    final batch = db.batch();
    for (final row in rows) {
      const where = 'id = ? AND updated_at = ?';
      final args = [row['id'], row['updated_at']];
      if (row['deleted'] == 1) {
        batch.delete('activities', where: where, whereArgs: args);
      } else {
        batch.update('activities', {'synced': 1}, where: where, whereArgs: args);
      }
    }
    await batch.commit(noResult: true);
  }

  /// The local `synced` flag is device bookkeeping and doesn't belong in the cloud.
  /// Oversized routes and samples are thinned for the cloud; the full
  /// versions stay on the recording device.
  Map<String, dynamic> _toCloud(Map<String, dynamic> row) {
    // `best_efforts` is derived from the samples on each device.
    final doc = Map<String, dynamic>.from(row)
      ..remove('synced')
      ..remove('best_efforts');
    final samples = doc['samples'];
    if (samples is String && samples.length > maxCloudSamplesChars) {
      doc['samples'] = _thinSamples(samples);
    }
    final samplesLength = doc['samples'] is String ? (doc['samples'] as String).length : 0;
    final routeLimit = min(maxCloudRouteChars, maxCloudRouteAndSamplesChars - samplesLength);
    final route = doc['route_polyline'];
    if (route is String && route.length > routeLimit) {
      final samples = RunSamples.decode(doc['samples']);
      final (thinned, breaks) = _thinRoute(route, routeLimit, samples?.routeBreaks ?? const []);
      doc['route_polyline'] = thinned;
      // The pause breaks point at route indices, which thinning renumbers.
      if (samples != null && samples.routeBreaks.isNotEmpty) {
        doc['samples'] = samples.withRouteBreaks(breaks).encode();
      }
    }
    return doc;
  }

  /// Keeps every n-th point, the last, and both sides of each pause break,
  /// so the route fits in [limit]. Returns the route and the renumbered
  /// breaks.
  static (String, List<int>) _thinRoute(String route, int limit, List<int> breaks) {
    final points = decodeRoute(route);
    if (points.length < 3) return (route, breaks);
    final step = (route.length / limit).ceil() + 1;
    final breakSet = breaks.toSet();
    final kept = <LatLng>[];
    final newBreaks = <int>[];
    for (var i = 0; i < points.length; i++) {
      final keep = i % step == 0 || i == points.length - 1 || breakSet.contains(i) || breakSet.contains(i + 1);
      if (!keep) continue;
      if (breakSet.contains(i)) newBreaks.add(kept.length);
      kept.add(points[i]);
    }
    return (encodeRoute(kept), newBreaks);
  }

  /// Like [_thinRoute], keeping the last sample and pause boundaries.
  /// Unreadable samples are dropped rather than blocking the run's upload.
  static String? _thinSamples(String samples) {
    final decoded = RunSamples.decode(samples);
    if (decoded == null) return null;
    var step = (samples.length / maxCloudSamplesChars).ceil() + 1;
    var thinned = decoded.thinned(step).encode();
    // Many pauses keep extra samples; thin harder until it fits.
    while (thinned.length > maxCloudSamplesChars && step < decoded.length) {
      step *= 2;
      thinned = decoded.thinned(step).encode();
    }
    return thinned.length > maxCloudSamplesChars ? null : thinned;
  }

  Future<CloudDataStatus> checkCloudData(String uid) async {
    try {
      final user = await _userRef(uid).get(_fromServer).timeout(commitTimeout);
      if (user.data()?['profile'] is Map) return CloudDataStatus.exists;
      final snapshot = await _activitiesRef(uid).limit(1).get(_fromServer).timeout(commitTimeout);
      return snapshot.docs.isEmpty ? CloudDataStatus.empty : CloudDataStatus.exists;
    } catch (e) {
      debugPrint('Cloud check failed: $e');
      return CloudDataStatus.unknown;
    }
  }

  /// Merges the cloud's activities into the local DB. Locally pending rows win
  /// until they're pushed; cloud tombstones remove local copies; synced local
  /// rows missing from the cloud were wiped elsewhere and are dropped.
  /// Throws [SyncException] if the cloud can't be read.
  Future<void> pullFromCloud(String uid) => _exclusive(() => _pull(uid));

  /// With [incremental], downloads only runs changed since the last pull,
  /// unless a full pull is due (see [fullPullInterval]).
  Future<void> _pull(String uid, {bool incremental = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final cursor = _readState(_cursorKey(uid));
    final fullAt = _readState(_fullAtKey(uid));
    var full = !incremental ||
        cursor == null ||
        fullAt == null ||
        now - fullAt >= fullPullInterval.inMilliseconds;

    final QuerySnapshot<Map<String, dynamic>> snapshot;
    final DocumentSnapshot<Map<String, dynamic>> userDoc;
    try {
      userDoc = await _userRef(uid).get(_fromServer).timeout(commitTimeout);
      // No account doc means the cloud was wiped elsewhere: only a full
      // listing can tell which local runs are gone.
      if (!userDoc.exists) full = true;
      final query = full
          ? _activitiesRef(uid)
          : _activitiesRef(uid).where('updated_at', isGreaterThan: cursor! - _cursorOverlapMs);
      snapshot = await query.get(_fromServer).timeout(commitTimeout);
    } catch (e) {
      throw SyncException(SyncError.unreachable);
    }

    final db = await LocalDatabase.instance.database;
    await _mergeProfile(db, userDoc.data()?['profile']);

    final pending = (await db.query('activities', columns: ['id'], where: 'synced = 0'))
        .map((r) => r['id'])
        .toSet();

    final batch = db.batch();
    final remoteIds = <String>{};
    final expiredTombstones = <DocumentReference<Map<String, dynamic>>>[];
    var newCursor = cursor ?? 0;
    for (final doc in snapshot.docs) {
      remoteIds.add(doc.id);
      final data = doc.data();
      final updatedAt = data['updated_at'];
      if (updatedAt is num && updatedAt.toInt() > newCursor) newCursor = updatedAt.toInt();
      if (pending.contains(doc.id)) continue;

      if (data['deleted'] == 1) {
        batch.delete('activities', where: 'id = ?', whereArgs: [doc.id]);
        if (full && updatedAt is num && now - updatedAt.toInt() > tombstoneTtl.inMilliseconds) {
          expiredTombstones.add(doc.reference);
        }
        continue;
      }
      final row = _rowFromCloud(doc.id, data);
      if (row == null) {
        debugPrint('Skipping malformed cloud activity ${doc.id}');
        continue;
      }
      batch.insert('activities', row, conflictAlgorithm: ConflictAlgorithm.replace);
    }

    if (full) {
      final syncedLocal = await db.query('activities', columns: ['id'], where: 'synced = 1');
      for (final r in syncedLocal) {
        if (!remoteIds.contains(r['id'])) {
          batch.delete('activities', where: 'id = ? AND synced = 1', whereArgs: [r['id']]);
        }
      }
    }

    await batch.commit(noResult: true);
    _writeState(_cursorKey(uid), newCursor);
    if (full) _writeState(_fullAtKey(uid), now);
    _lastFullSync = DateTime.now();
    onLocalDataChanged?.call();

    if (expiredTombstones.isNotEmpty) await _deleteCloudDocs(expiredTombstones);
  }

  /// Best effort: a failure just leaves the tombstones for next time.
  Future<void> _deleteCloudDocs(List<DocumentReference<Map<String, dynamic>>> refs) async {
    try {
      for (var i = 0; i < refs.length; i += batchLimit) {
        final batch = _firestore.batch();
        for (final ref in refs.sublist(i, min(i + batchLimit, refs.length))) {
          batch.delete(ref);
        }
        await batch.commit().timeout(commitTimeout);
      }
    } catch (e) {
      debugPrint('Tombstone cleanup failed: $e');
    }
  }

  /// Last writer wins on `updated_at`; an unsynced local edit is only
  /// overwritten by a strictly newer cloud copy.
  Future<void> _mergeProfile(Database db, Object? remote) async {
    if (remote is! Map) return;
    final remoteAt = (remote['updated_at'] as num?)?.toInt() ?? 0;
    final local = await LocalDatabase.instance.getUserProfile();
    if (local != null) {
      final localAt = local['updated_at'] as int? ?? 0;
      if (local['synced'] == 1 ? remoteAt < localAt : remoteAt <= localAt) return;
    }
    // Coerce defensively: one malformed field must not fail every sync.
    num? n(String k) => remote[k] is num ? remote[k] as num : null;
    String str(String k, [String fallback = '']) => remote[k] is String ? remote[k] as String : fallback;
    final goal = n('weekly_goal_m')?.toDouble();
    await LocalDatabase.instance.updateUserProfile({
      // Absent means no device has set one yet (older versions merge around
      // it and never remove it), so keep whatever is local.
      if (remote.containsKey('weekly_goal_m'))
        'weekly_goal_m': goal != null && goal > 0 ? goal : null,
      'goal': str('goal'),
      'experience_level': str('experience_level'),
      'gender': str('gender'),
      'age': n('age')?.toInt() ?? 25,
      'height': n('height')?.toDouble() ?? 170.0,
      'weight': n('weight')?.toDouble() ?? 70.0,
      'activity_level': str('activity_level'),
      'units_preference': str('units_preference', 'km'),
      'updated_at': remoteAt,
      'synced': 1,
    });
  }

  /// Keeps only known columns and coerces numbers, since Firestore may hand
  /// back an int where SQLite and the model expect a double. Returns null if a
  /// required field is missing.
  Map<String, dynamic>? _rowFromCloud(String id, Map<String, dynamic> data) {
    num? n(String k) => data[k] is num ? data[k] as num : null;
    final start = n('start_time'), end = n('end_time'), distance = n('distance_meters'),
        duration = n('duration_seconds'), pace = n('avg_pace'), calories = n('calories_estimate');
    if (start == null || end == null || distance == null || duration == null ||
        pace == null || calories == null) {
      return null;
    }
    final row = {
      for (final k in _activityColumns)
        if (data.containsKey(k)) k: data[k],
    };
    return row
      ..['id'] = id
      ..['type'] = data['type'] is String ? data['type'] : 'run'
      ..['start_time'] = start.toInt()
      ..['end_time'] = end.toInt()
      ..['distance_meters'] = distance.toDouble()
      ..['duration_seconds'] = duration.toInt()
      ..['avg_pace'] = pace.toDouble()
      ..['calories_estimate'] = calories.toDouble()
      ..['steps'] = n('steps')?.toInt() ?? 0
      ..['samples'] = data['samples'] is String ? data['samples'] : null
      ..['elevation_gain'] = n('elevation_gain')?.toDouble()
      ..['best_efforts'] = _bestEffortsOf(data['samples'])
      ..['updated_at'] = n('updated_at')?.toInt() ?? end.toInt()
      ..['synced'] = 1
      ..['deleted'] = 0;
  }

  /// Worked out once on pull, so records never need to read samples.
  static String? _bestEffortsOf(Object? samples) {
    final decoded = RunSamples.decode(samples);
    return decoded == null ? null : BestEfforts.fromSamples(decoded).encode();
  }

  /// Permanently deletes the account's runs and profile from the cloud.
  /// Throws [SyncException] unless everything was deleted.
  Future<void> wipeCloudData(String uid) => _exclusive(() async {
        try {
          final snapshot = await _activitiesRef(uid).get(_fromServer).timeout(commitTimeout);
          final docs = snapshot.docs;
          for (var i = 0; i < docs.length; i += batchLimit) {
            final batch = _firestore.batch();
            for (final doc in docs.sublist(i, min(i + batchLimit, docs.length))) {
              batch.delete(doc.reference);
            }
            await batch.commit().timeout(commitTimeout);
          }
          await _userRef(uid).delete().timeout(commitTimeout);
        } catch (e) {
          debugPrint('Wipe cloud data failed: $e');
          throw SyncException(SyncError.wipeFailed);
        }
      });
}

final syncEngineProvider = Provider<SyncEngine>((ref) {
  final engine = SyncEngine(prefs: ref.read(sharedPreferencesProvider))
    ..onLocalDataChanged = () async {
      ref.read(progressProvider.notifier).refresh();
      ref.invalidate(profileProvider);
      final units = (await LocalDatabase.instance.getUserProfile())?['units_preference'];
      if (units == 'km' || units == 'mi') {
        ref.read(isKmProvider.notifier).applyFromProfile(units == 'km');
      }
    };

  // When a user logs in, push any local "guest" runs and merge in their cloud
  // history. Without a local profile the user hasn't yet chosen between
  // Sync Now and Start Fresh, so pulling here would pre-empt that choice.
  ref.listen<User?>(authProvider, (previous, next) async {
    if (next != null && previous == null &&
        await LocalDatabase.instance.getUserProfile() != null) {
      engine.fullSync(force: true);
    }
  });

  return engine;
});

/// Local changes not yet in the cloud. Auto-disposed so each visit re-reads.
final pendingSyncCountProvider = FutureProvider.autoDispose<int>((ref) async {
  final db = await LocalDatabase.instance.database;
  final activities = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM activities WHERE synced = 0')) ??
      0;
  final profile = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM user_profile WHERE synced = 0')) ??
      0;
  return activities + profile;
});
