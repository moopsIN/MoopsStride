import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/features/progress/domain/recap.dart';
import 'package:stride/features/progress/providers/progress_provider.dart';

/// Recap periods the user dismissed ([RecapPeriod.key]s). Device only: a
/// dismissed card stays dismissed on this phone.
class RecapDismissals extends Notifier<Set<String>> {
  static const _key = 'recap_dismissed';

  @override
  Set<String> build() => (ref.read(sharedPreferencesProvider).getStringList(_key) ?? const []).toSet();

  void dismiss(RecapPeriod period) {
    state = {...state, period.key};
    ref.read(sharedPreferencesProvider).setStringList(_key, state.toList()..sort());
  }
}

final recapDismissalsProvider = NotifierProvider<RecapDismissals, Set<String>>(RecapDismissals.new);

/// "Now" for picking the recap; overridden in tests.
final recapClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The recap the home screen offers right now, if any.
final homeRecapProvider = Provider<Recap?>((ref) {
  final progress = ref.watch(progressProvider);
  if (progress.isLoading) return null;
  return Recap.toShow(ref.watch(recapClockProvider)(), progress.activities, ref.watch(recapDismissalsProvider));
});
