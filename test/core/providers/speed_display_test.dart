import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';

Future<ProviderContainer> container(Map<String, Object> initial) async {
  SharedPreferences.setMockInitialValues(initial);
  final prefs = await SharedPreferences.getInstance();
  return ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
}

void main() {
  test('defaults to speed', () async {
    final c = await container({});
    expect(c.read(speedDisplayProvider), SpeedDisplay.speed);
  });

  test('remembers the choice across restarts', () async {
    final c = await container({});
    c.read(speedDisplayProvider.notifier).set(SpeedDisplay.pace);
    expect(c.read(speedDisplayProvider), SpeedDisplay.pace);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('speedDisplay'), 'pace');

    final restarted = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    expect(restarted.read(speedDisplayProvider), SpeedDisplay.pace);
  });

  test('an unknown saved value falls back to speed', () async {
    final c = await container({'speedDisplay': 'furlongsPerFortnight'});
    expect(c.read(speedDisplayProvider), SpeedDisplay.speed);
  });

  test('is independent of the distance unit', () async {
    final c = await container({'speedDisplay': 'pace', 'isKm': false});
    expect(c.read(speedDisplayProvider), SpeedDisplay.pace);
    expect(c.read(isKmProvider), isFalse);
  });
}
