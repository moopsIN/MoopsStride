import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/features/progress/domain/weekly_goal.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('sharedPreferencesProvider must be overridden in ProviderScope');
});

class PreferencesNotifier extends Notifier<bool> {
  @override
  bool build() {
    final prefs = ref.read(sharedPreferencesProvider);
    return prefs.getBool('isKm') ?? true;
  }

  /// A user's choice: saved to the synced profile so other devices follow.
  /// A preset weekly goal is rounded to a whole 5 in the new unit (10 km →
  /// 5 mi) rather than becoming an odd 6.2 mi; a custom goal is left exact.
  Future<void> setKm(bool isKm) async {
    final changed = state != isKm;
    applyFromProfile(isKm);
    final db = LocalDatabase.instance;
    if (!await db.setUnitsPreference(isKm ? 'km' : 'mi')) return;
    final goal = (await db.getUserProfile())?['weekly_goal_m'];
    final wasPreset = goal is num && WeeklyGoal.presetFor(goal.toDouble(), isKm: !isKm) != null;
    if (changed && goal is num && goal > 0 && wasPreset) {
      await db.updateUserProfile({'weekly_goal_m': WeeklyGoal.snapToUnit(goal.toDouble(), isKm: isKm)});
      ref.invalidate(profileProvider);
    }
    ref.read(syncEngineProvider).syncUnsyncedActivities();
  }

  /// Adopts the unit from a synced profile without writing it back.
  void applyFromProfile(bool isKm) {
    state = isKm;
    ref.read(sharedPreferencesProvider).setBool('isKm', isKm);
  }
}

/// Before units synced, onboarding always stored 'km' in the profile. Copy
/// the device's real choice in once, so the first pull can't flip a miles
/// user back to km.
Future<void> migrateUnitsToProfile(SharedPreferences prefs) async {
  if (prefs.getBool('units_in_profile') == true) return;
  final isKm = prefs.getBool('isKm') ?? true;
  await LocalDatabase.instance.setUnitsPreference(isKm ? 'km' : 'mi');
  await prefs.setBool('units_in_profile', true);
}

final isKmProvider = NotifierProvider<PreferencesNotifier, bool>(() {
  return PreferencesNotifier();
});

/// Speed vs pace. A display choice only (both derive from the same run
/// data), so it stays on this device and isn't synced.
class SpeedDisplayNotifier extends Notifier<SpeedDisplay> {
  static const _key = 'speedDisplay';

  @override
  SpeedDisplay build() {
    final saved = ref.read(sharedPreferencesProvider).getString(_key);
    return SpeedDisplay.values.firstWhere((m) => m.name == saved, orElse: () => SpeedDisplay.speed);
  }

  void set(SpeedDisplay mode) {
    state = mode;
    ref.read(sharedPreferencesProvider).setString(_key, mode.name);
  }
}

final speedDisplayProvider = NotifierProvider<SpeedDisplayNotifier, SpeedDisplay>(SpeedDisplayNotifier.new);

class KgNotifier extends Notifier<bool> {
  @override
  bool build() {
    final prefs = ref.read(sharedPreferencesProvider);
    return prefs.getBool('isKg') ?? true;
  }

  void setKg(bool isKg) {
    state = isKg;
    ref.read(sharedPreferencesProvider).setBool('isKg', isKg);
  }
}

final isKgProvider = NotifierProvider<KgNotifier, bool>(() {
  return KgNotifier();
});

/// A device-only on/off preference stored under [key].
class DeviceSwitchNotifier extends Notifier<bool> {
  final String key;
  final bool fallback;
  DeviceSwitchNotifier(this.key, {required this.fallback});

  @override
  bool build() => ref.read(sharedPreferencesProvider).getBool(key) ?? fallback;

  void set(bool value) {
    state = value;
    ref.read(sharedPreferencesProvider).setBool(key, value);
  }
}

/// Voice at each km/mi and at the finish. On by default; device only.
final spokenUpdatesProvider =
    NotifierProvider<DeviceSwitchNotifier, bool>(() => DeviceSwitchNotifier('spokenUpdates', fallback: true));

/// Speak only when headphones are connected, never through the speaker.
/// Off for new users; on for people updating from 1.0.x (see
/// [migrateSpokenUpdatesDefault]), so a phone doesn't start talking in
/// public without warning. Device only.
final spokenHeadphonesOnlyProvider = NotifierProvider<DeviceSwitchNotifier, bool>(
    () => DeviceSwitchNotifier(spokenHeadphonesOnlyKey, fallback: false));

const spokenHeadphonesOnlyKey = 'spokenHeadphonesOnly';

/// On the first launch of 1.2: people who already used the app (they have
/// a profile) get spoken updates through headphones only. New installs keep
/// the plain default. Runs once.
Future<void> migrateSpokenUpdatesDefault(SharedPreferences prefs) async {
  if (prefs.containsKey(spokenHeadphonesOnlyKey)) return;
  final existingUser = await LocalDatabase.instance.getUserProfile() != null;
  await prefs.setBool(spokenHeadphonesOnlyKey, existingUser);
}

/// Pause when the runner stops, resume when they go. Off by default; device only.
final autoPauseProvider = NotifierProvider<DeviceSwitchNotifier, bool>(() => DeviceSwitchNotifier('autoPause', fallback: false));

/// The app's language: null follows the phone (the default), else one of
/// the app's languages. Device only, like the theme.
class AppLanguageNotifier extends Notifier<Locale?> {
  static const _key = 'appLanguage';

  /// Stored codes and the locales they mean.
  static const choices = {
    'en': Locale('en'),
    'es': Locale('es'),
    'pt': Locale('pt', 'BR'),
    'de': Locale('de'),
  };

  @override
  Locale? build() => choices[ref.read(sharedPreferencesProvider).getString(_key)];

  /// Null goes back to following the phone.
  void set(Locale? locale) {
    state = locale;
    final prefs = ref.read(sharedPreferencesProvider);
    if (locale == null) {
      prefs.remove(_key);
    } else {
      prefs.setString(_key, locale.languageCode);
    }
  }
}

final appLanguageProvider = NotifierProvider<AppLanguageNotifier, Locale?>(AppLanguageNotifier.new);
