import 'package:flutter_test/flutter_test.dart';
import 'package:stride/core/utils/formatters.dart';

void main() {
  group('formatPace', () {
    test('converts speed to min/km and min/mi', () {
      expect(formatPace(12, isKm: true), '5\'00"');
      expect(formatPace(10, isKm: true), '6\'00"');
      expect(formatPace(10 * kmPerMile, isKm: false), '6\'00"');
    });

    test('hides meaningless pace when barely moving', () {
      expect(formatPace(0, isKm: true), '--\'--"');
      expect(formatPace(0.5, isKm: true), '--\'--"');
      expect(formatPace(-3, isKm: true), '--\'--"');
      // Just under 1 mph is still a crawl in miles.
      expect(formatPace(1.5, isKm: false), '--\'--"');
    });

    test('survives NaN and infinity', () {
      expect(formatPace(double.nan, isKm: true), '--\'--"');
      expect(formatPace(double.infinity, isKm: true), '--\'--"');
      expect(formatPace(double.negativeInfinity, isKm: false), '--\'--"');
    });

    test('rounds seconds and carries into minutes', () {
      // 3600/11.99 = 300.25 s -> 5'00"; 3600/9.995 = 360.18 s -> 6'00"
      expect(formatPace(11.99, isKm: true), '5\'00"');
      expect(formatPace(9.995, isKm: true), '6\'00"');
      // 59.6 s rounds up to the next minute, never 4'60".
      expect(formatPace(3600 / 299.6, isKm: true), '5\'00"');
    });

    test('slow paces get more than two minute digits', () {
      expect(formatPace(1, isKm: true), '60\'00"');
    });
  });

  group('formatSpeed', () {
    test('km/h and mph to one decimal', () {
      expect(formatSpeed(9.74, isKm: true), '9.7');
      expect(formatSpeed(16.09344, isKm: false), '10.0');
      expect(formatSpeed(0.06, isKm: true), '0.1');
    });

    test('-- for stationary, negative and invalid input', () {
      expect(formatSpeed(0, isKm: true), '--');
      expect(formatSpeed(0.04, isKm: true), '--');
      expect(formatSpeed(-1, isKm: true), '--');
      expect(formatSpeed(double.nan, isKm: true), '--');
      expect(formatSpeed(double.infinity, isKm: false), '--');
    });

    test('uses the locale decimal separator', () {
      expect(formatSpeed(9.74, isKm: true, decimalSeparator: ','), '9,7');
      expect(formatSpeed(123.45, isKm: true, decimalSeparator: ','), '123,5');
    });
  });

  group('speed or pace', () {
    test('units per mode and distance unit', () {
      expect(speedUnit(SpeedDisplay.speed, isKm: true), 'km/h');
      expect(speedUnit(SpeedDisplay.speed, isKm: false), 'mph');
      expect(speedUnit(SpeedDisplay.pace, isKm: true), '/km');
      expect(speedUnit(SpeedDisplay.pace, isKm: false), '/mi');
    });

    test('formats by mode', () {
      expect(formatSpeedOrPace(12, isKm: true, mode: SpeedDisplay.speed), '12.0');
      expect(formatSpeedOrPace(12, isKm: true, mode: SpeedDisplay.pace), '5\'00"');
      expect(formatSpeedOrPace(12, isKm: true, mode: SpeedDisplay.speed, decimalSeparator: ','), '12,0');
      expect(formatSpeedOrPace(0, isKm: false, mode: SpeedDisplay.speed), '--');
    });
  });

  group('formatDuration', () {
    test('mm:ss under an hour, h:mm:ss from an hour', () {
      expect(formatDuration(0), '00:00');
      expect(formatDuration(59), '00:59');
      expect(formatDuration(65), '01:05');
      expect(formatDuration(3599), '59:59');
      expect(formatDuration(3600), '1:00:00');
      expect(formatDuration(3725), '1:02:05');
      expect(formatDuration(100 * 3600), '100:00:00');
    });

    test('negative durations clamp to zero', () {
      expect(formatDuration(-5), '00:00');
    });
  });

  group('parseUserDouble', () {
    test('accepts either decimal separator', () {
      expect(parseUserDouble('58.5'), 58.5);
      expect(parseUserDouble('58,5'), 58.5);
      expect(parseUserDouble(' 70 '), 70);
    });

    test('handles grouping in both styles', () {
      expect(parseUserDouble('1,234.5'), 1234.5);
      expect(parseUserDouble('1.234,5'), 1234.5);
    });

    test('rejects junk', () {
      expect(parseUserDouble(''), isNull);
      expect(parseUserDouble('   '), isNull);
      expect(parseUserDouble('abc'), isNull);
      expect(parseUserDouble('5,5,5x'), isNull);
      expect(parseUserDouble('NaN'), isNull);
      expect(parseUserDouble('Infinity'), isNull);
    });
  });

  group('unit conversions', () {
    test('kg and lbs round-trip', () {
      expect(lbsToKg(kgToLbs(72.5)), closeTo(72.5, 1e-9));
      expect(kgToLbs(1), closeTo(2.20462, 1e-5));
    });

    test('height in feet and inches', () {
      expect(formatHeightToFtIn(175), '5\' 9"');
      expect(formatHeightToFtIn(0), '--');
      expect(formatHeightToFtIn(-10), '--');
      // 182.88 cm is exactly 6 ft: never 5' 12".
      expect(formatHeightToFtIn(182.88), '6\' 0"');
    });
  });
}
