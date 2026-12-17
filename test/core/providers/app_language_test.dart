import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';

void main() {
  late SharedPreferences prefs;
  ProviderContainer make() => ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('spoken updates through headphones only', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDatabase.pathOverride = inMemoryDatabasePath;
    });

    test('on for people updating (they have a profile), off for new installs, set once', () async {
      final db = LocalDatabase.instance;
      await (await db.database).delete('user_profile');
      await migrateSpokenUpdatesDefault(prefs);
      expect(prefs.getBool(spokenHeadphonesOnlyKey), isFalse, reason: 'new install');

      await prefs.remove(spokenHeadphonesOnlyKey);
      await db.updateUserProfile({'goal': 'Fun'});
      await migrateSpokenUpdatesDefault(prefs);
      expect(prefs.getBool(spokenHeadphonesOnlyKey), isTrue, reason: 'updating from 1.0.x');

      await prefs.setBool(spokenHeadphonesOnlyKey, false); // the user's own choice
      await migrateSpokenUpdatesDefault(prefs);
      expect(prefs.getBool(spokenHeadphonesOnlyKey), isFalse);
    });
  });

  test('follows the phone by default', () {
    final c = make();
    addTearDown(c.dispose);
    expect(c.read(appLanguageProvider), isNull);
  });

  test('a chosen language is remembered across launches, and can go back to the phone\'s', () {
    final c = make();
    c.read(appLanguageProvider.notifier).set(const Locale('pt', 'BR'));
    expect(c.read(appLanguageProvider), const Locale('pt', 'BR'));
    c.dispose();

    final again = make();
    expect(again.read(appLanguageProvider), const Locale('pt', 'BR'));
    again.read(appLanguageProvider.notifier).set(null);
    expect(again.read(appLanguageProvider), isNull);
    expect(prefs.getString('appLanguage'), isNull);
    again.dispose();
  });

  test('an unknown stored value falls back to the phone', () async {
    SharedPreferences.setMockInitialValues({'appLanguage': 'fr'});
    prefs = await SharedPreferences.getInstance();
    final c = make();
    addTearDown(c.dispose);
    expect(c.read(appLanguageProvider), isNull);
  });

  test('notifications and spoken updates use the chosen language', () {
    final c = make();
    addTearDown(c.dispose);
    c.read(appLanguageProvider.notifier).set(const Locale('de'));
    expect(c.read(appLocaleProvider), const Locale('de'));
    c.read(appLanguageProvider.notifier).set(const Locale('es'));
    expect(c.read(appLocaleProvider), const Locale('es'));
  });
}
