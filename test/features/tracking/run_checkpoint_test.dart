import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:stride/features/tracking/data/run_checkpoint.dart';
import 'package:stride/features/tracking/models/split.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('stride_checkpoint');
    RunCheckpointStore.directoryOverride = dir;
  });

  tearDown(() {
    RunCheckpointStore.directoryOverride = null;
    dir.deleteSync(recursive: true);
  });

  test('an unfinished run survives save and load, splits included', () async {
    final splits = SplitRecorder(1000)..update(1200, 300);
    final store = RunCheckpointStore();
    await store.save(RunCheckpoint(
      startTime: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      elapsed: const Duration(seconds: 420),
      route: const [LatLng(22.7, 75.8), LatLng(22.71, 75.81)],
      distanceMeters: 1200,
      steps: 640,
      calories: 88.5,
      splits: splits,
    ));

    final back = await RunCheckpointStore().load();
    expect(back, isNotNull);
    expect(back!.elapsed.inSeconds, 420);
    expect(back.route, hasLength(2));
    expect(back.steps, 640);
    expect(back.splits.splits.single.durationSeconds, 300);
    // The restored recorder continues where it left off.
    back.splits.update(2000, 600);
    expect(back.splits.splits.last.durationSeconds, 300);
  });

  test('clear removes it, and a save queued before clear cannot revive it', () async {
    final store = RunCheckpointStore();
    final cp = RunCheckpoint(
      startTime: DateTime.now(),
      elapsed: Duration.zero,
      route: const [],
      distanceMeters: 0,
      steps: 0,
      calories: 0,
      splits: SplitRecorder(1000),
    );
    store.save(cp);
    await store.clear();
    expect(await store.load(), isNull);
  });

  test('a corrupt file is ignored', () async {
    File('${dir.path}/active_run.json').writeAsStringSync('{not json');
    expect(await RunCheckpointStore().load(), isNull);
  });
}
