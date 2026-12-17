import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/features/tracking/domain/run_announcer.dart';

RunAnnouncer announcer(String lang, [String? country]) => RunAnnouncer.forLocale(Locale(lang, country));

/// km/h for a pace of [seconds] per km (or per mile with [perMile]).
double kmhForPace(int seconds, {bool perMile = false}) => 3600 / seconds * (perMile ? kmPerMile : 1);

void main() {
  group('app language', () {
    test('follows the phone where the app has the language, else English', () {
      expect(appLocaleFor(const Locale('es', 'MX')), const Locale('es'));
      expect(appLocaleFor(const Locale('pt', 'PT')), const Locale('pt', 'BR'));
      expect(appLocaleFor(const Locale('de', 'AT')), const Locale('de'));
      expect(appLocaleFor(const Locale('fr', 'FR')), const Locale('en'));
    });
  });

  group('notification text', () {
    test('running: distance and speed only (the system ticks the time), locale number style', () {
      String text(RunAnnouncer a, {SpeedDisplay mode = SpeedDisplay.speed, bool isKm = true}) => a.notification(
            durationSeconds: 1095,
            distanceMeters: 3050,
            speedKmH: 11.3,
            isKm: isKm,
            mode: mode,
          );
      expect(text(announcer('en')), '3.05 km · 11.3 km/h');
      expect(text(announcer('de')), '3,05 km · 11,3 km/h');
      expect(text(announcer('en'), mode: SpeedDisplay.pace), '3.05 km · 5\'19" /km');
      expect(text(announcer('en'), isKm: false), '1.90 mi · 7.0 mph');
    });

    test('paused freezes with a label and the time, and drops the speed', () {
      String paused(RunAnnouncer a, {bool auto = false}) => a.notification(
            durationSeconds: 1095,
            distanceMeters: 3050,
            speedKmH: 11.3,
            isKm: true,
            mode: SpeedDisplay.speed,
            paused: !auto,
            autoPaused: auto,
          );
      expect(paused(announcer('en')), 'Paused · 18:15 · 3.05 km');
      expect(paused(announcer('es'), auto: true), 'Pausa automática · 18:15 · 3,05 km');
      expect(paused(announcer('pt', 'BR')), 'Pausado · 18:15 · 3,05 km');
    });
  });

  group('spoken durations', () {
    test('minutes and bare seconds, hours without seconds, plurals', () {
      final en = announcer('en');
      expect(en.spokenDuration(664), '11 minutes 4');
      expect(en.spokenDuration(61), '1 minute 1');
      expect(en.spokenDuration(60), '1 minute');
      expect(en.spokenDuration(45), '45 seconds');
      expect(en.spokenDuration(1), '1 second');
      expect(en.spokenDuration(3600), '1 hour');
      expect(en.spokenDuration(3900 + 59), '1 hour 5 minutes');
      expect(en.spokenDuration(7260), '2 hours 1 minute');
      expect(announcer('de').spokenDuration(664), '11 Minuten 4');
      expect(announcer('es').spokenDuration(60), '1 minuto');
    });
  });

  group('split phrases', () {
    test('distance, total time and the split\'s pace', () {
      expect(
        announcer('en').split(
          number: 2,
          elapsedSeconds: 664,
          splitSpeedKmH: kmhForPace(332),
          isKm: true,
          mode: SpeedDisplay.pace,
        ),
        '2 kilometres. Time 11 minutes 4. Pace 5 minutes 32 per kilometre.',
      );
      expect(
        announcer('es').split(
          number: 2,
          elapsedSeconds: 664,
          splitSpeedKmH: kmhForPace(332),
          isKm: true,
          mode: SpeedDisplay.pace,
        ),
        '2 kilómetros. Tiempo 11 minutos 4. Ritmo 5 minutos 32 por kilómetro.',
      );
    });

    test('speed when that is the setting, in the locale number style', () {
      final phrase = announcer('de').split(
        number: 1,
        elapsedSeconds: 333,
        splitSpeedKmH: 10.8,
        isKm: true,
        mode: SpeedDisplay.speed,
      );
      expect(phrase, '1 Kilometer. Zeit 5 Minuten 33. Tempo 10,8 Kilometer pro Stunde.');
    });

    test('miles, singular', () {
      final phrase = announcer('pt', 'BR').split(
        number: 1,
        elapsedSeconds: 530,
        splitSpeedKmH: kmhForPace(530, perMile: true),
        isKm: false,
        mode: SpeedDisplay.pace,
      );
      expect(phrase, '1 milha. Tempo 8 minutos 50. Ritmo 8 minutos 50 por milha.');
    });
  });

  group('finish', () {
    test('distance, time and average pace', () {
      String finish(RunAnnouncer a) =>
          a.finish(distanceMeters: 5230, durationSeconds: 1925, isKm: true, mode: SpeedDisplay.pace);
      expect(finish(announcer('en')), 'Finished. 5.23 kilometres in 32 minutes 5. Pace 6 minutes 8 per kilometre.');
      expect(finish(announcer('de')), 'Geschafft. 5,23 Kilometer in 32 Minuten 5. Pace 6 Minuten 8 pro Kilometer.');
    });

    test('a run with no distance just gives the time', () {
      expect(
        announcer('en').finish(distanceMeters: 0, durationSeconds: 90, isKm: true, mode: SpeedDisplay.speed),
        'Finished. 0.00 kilometres in 1 minute 30.',
      );
    });
  });

  test('auto-pause cues in every language', () {
    for (final (lang, country) in [('en', null), ('es', null), ('pt', 'BR'), ('de', null)]) {
      final a = announcer(lang, country);
      expect(a.paused, isNotEmpty);
      expect(a.resumed, isNotEmpty);
    }
  });
}
