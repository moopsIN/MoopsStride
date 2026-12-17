import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/progress/domain/records.dart';
import 'package:stride/features/tracking/models/run_samples.dart';

/// Best efforts of every run with samples, for records. Run lists are read
/// without samples (they're large), so each run's samples are read and
/// reduced to its best efforts once, then kept in memory. A run's samples
/// never change after it's saved, so the cache only grows and shrinks.
class BestEffortsStore {
  /// Shorter runs can't hold a record distance.
  static double get minDistanceMeters => RecordId.fastest1k.meters!;

  /// Runs read per query, to stay well under SQLite's variable limit.
  static const int chunkSize = 50;

  final Map<String, BestEfforts> _cache = {};

  Future<Map<String, BestEfforts>> load() async {
    final ids = await LocalDatabase.instance.getSampledRunIds(minDistanceMeters: minDistanceMeters);
    _cache.removeWhere((id, _) => !ids.contains(id));
    final missing = ids.where((id) => !_cache.containsKey(id)).toList();
    for (var i = 0; i < missing.length; i += chunkSize) {
      final chunk = missing.sublist(i, (i + chunkSize).clamp(0, missing.length));
      final rows = await LocalDatabase.instance.getSamples(chunk);
      for (final id in chunk) {
        final samples = RunSamples.decode(rows[id]);
        _cache[id] = samples == null ? BestEfforts.none : BestEfforts.fromSamples(samples);
      }
    }
    return Map.unmodifiable(_cache);
  }

  /// Forget everything; for when the runs on the device are replaced.
  @visibleForTesting
  void clear() => _cache.clear();
}

final bestEffortsStoreProvider = Provider<BestEffortsStore>((ref) => BestEffortsStore());
