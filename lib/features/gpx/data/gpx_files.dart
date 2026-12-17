import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:stride/features/gpx/domain/gpx_export.dart';
import 'package:stride/features/tracking/models/activity_model.dart';

/// Getting GPX files in and out: the system document picker (no storage
/// permission), files opened or shared from other apps, and sharing a run.
class GpxFiles {
  static const MethodChannel _channel = MethodChannel('stride/gpx');

  /// Lets the user pick a file. Null if they cancelled or it couldn't be read.
  Future<Uint8List?> pick() async {
    try {
      return await _channel.invokeMethod<Uint8List>('pick');
    } catch (e) {
      debugPrint('GPX pick failed: $e');
      return null;
    }
  }

  /// A file another app opened or shared with Stride, once (it's consumed).
  /// Throws [GpxReadFailed] when one arrived but couldn't be read.
  Future<Uint8List?> takeIncoming() async {
    try {
      return await _channel.invokeMethod<Uint8List>('takeIncoming');
    } on PlatformException catch (e) {
      if (e.code == 'COPY_FAILED') throw const GpxReadFailed();
      return null;
    } catch (_) {
      return null;
    }
  }

  /// [onIncoming] runs when a file arrives while the app is open.
  void listen(VoidCallback onIncoming) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'incoming') onIncoming();
    });
  }

  void stopListening() => _channel.setMethodCallHandler(null);

  /// Shares [run] as a .gpx file through the system share sheet.
  Future<void> share(ActivityModel run, {required String text}) async {
    final gpx = gpxFor(run);
    final dir = await getTemporaryDirectory();
    final t = run.startTime;
    String two(int v) => v.toString().padLeft(2, '0');
    final name = 'stride_${t.year}-${two(t.month)}-${two(t.day)}_${two(t.hour)}${two(t.minute)}.gpx';
    final file = File('${dir.path}/$name');
    await file.writeAsString(gpx, flush: true);
    // ignore: deprecated_member_use
    await Share.shareXFiles([XFile(file.path, mimeType: 'application/gpx+xml')], text: text);
  }
}

/// A file was handed to Stride but couldn't be read.
class GpxReadFailed implements Exception {
  const GpxReadFailed();
}

final gpxFilesProvider = Provider<GpxFiles>((ref) => GpxFiles());
