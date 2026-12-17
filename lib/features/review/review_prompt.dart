import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/providers/preferences_provider.dart';

/// The happy moments that may ask for a review.
enum ReviewMoment {
  /// A run was just saved (and kept).
  runSaved,

  /// A badge or level celebration was just closed.
  celebrationClosed,
}

/// When to ask for a Play Store review. Google decides whether the dialog
/// actually appears and has its own limits; these rules keep Stride from
/// asking at bad moments or too often.
abstract final class ReviewPolicy {
  /// A run saved only counts from the user's third.
  static const int minRuns = 3;

  /// A celebration counts from the second run (the first run's badge is
  /// too early to ask).
  static const int minRunsForCelebration = 2;

  /// Never in the first days after install.
  static const Duration installGrace = Duration(days: 2);

  /// At most once per this period.
  static const Duration cooldown = Duration(days: 90);

  static bool shouldAsk({
    required ReviewMoment moment,
    required DateTime now,
    required DateTime? firstSeen,
    required DateTime? lastAsked,
    required int savedRuns,
    required bool runKept,
    required bool inRun,
  }) {
    if (inRun || !runKept) return false;
    // Unknown install time: treat as just installed.
    if (firstSeen == null || now.difference(firstSeen) < installGrace) return false;
    if (lastAsked != null && now.difference(lastAsked) < cooldown) return false;
    return switch (moment) {
      ReviewMoment.runSaved => savedRuns >= minRuns,
      ReviewMoment.celebrationClosed => savedRuns >= minRunsForCelebration,
    };
  }
}

/// Remembers when the app was first seen and when a review was last asked
/// for (device only), and asks Google's in-app review flow when the policy
/// allows.
class ReviewPrompter {
  static const _firstSeenKey = 'review_first_seen';
  static const _lastAskedKey = 'review_last_asked';

  final SharedPreferences prefs;
  final Future<bool> Function() _request;

  ReviewPrompter(this.prefs, {@visibleForTesting Future<bool> Function()? request})
      : _request = request ?? _playReview;

  static Future<bool> _playReview() async {
    final review = InAppReview.instance;
    if (!await review.isAvailable()) return false;
    await review.requestReview();
    return true;
  }

  DateTime? _read(String key) {
    final ms = prefs.getInt(key);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Call on every launch; only the first one is kept. Users updating from
  /// an older version start their grace period at the update.
  Future<void> markFirstSeen(DateTime now) async {
    if (prefs.getInt(_firstSeenKey) == null) await prefs.setInt(_firstSeenKey, now.millisecondsSinceEpoch);
  }

  /// Asks for a review if the policy allows. Returns true if the request
  /// went to Google (which may still show nothing).
  Future<bool> maybeAsk(ReviewMoment moment, {required bool runKept, bool inRun = false, DateTime? now}) async {
    final at = now ?? DateTime.now();
    try {
      final savedRuns = await LocalDatabase.instance.countActivities();
      final ok = ReviewPolicy.shouldAsk(
        moment: moment,
        now: at,
        firstSeen: _read(_firstSeenKey),
        lastAsked: _read(_lastAskedKey),
        savedRuns: savedRuns,
        runKept: runKept,
        inRun: inRun,
      );
      if (!ok) return false;
      // Count the attempt even if Google shows nothing, so the cooldown holds.
      await prefs.setInt(_lastAskedKey, at.millisecondsSinceEpoch);
      return await _request();
    } catch (e) {
      debugPrint('Review prompt skipped: $e');
      return false;
    }
  }
}

final reviewPrompterProvider = Provider<ReviewPrompter>((ref) => ReviewPrompter(ref.read(sharedPreferencesProvider)));
