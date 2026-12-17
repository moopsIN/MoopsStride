String formatHeightToFtIn(double cm) {
  if (cm <= 0) return '--';
  final inches = cm / 2.54;
  final feet = (inches / 12).floor();
  final remainingInches = (inches % 12).round();
  
  if (feet == 0 && remainingInches == 0) return '--';
  return '$feet\' $remainingInches"';
}

double kgToLbs(double kg) {
  return kg * 2.20462;
}

double lbsToKg(double lbs) {
  return lbs / 2.20462;
}

const double kmPerMile = 1.609344;

/// How speed is shown: as speed (km/h or mph), or as pace (time per km or
/// mile). Both are derived from the same stored data.
enum SpeedDisplay { speed, pace }

/// Speed in km/h (or mph when [isKm] is false) to one decimal, e.g. 9.7.
/// Returns -- for no movement or invalid input. [decimalSeparator] lets
/// locales that write 9,7 get their own format.
String formatSpeed(double speedKmH, {required bool isKm, String decimalSeparator = '.'}) {
  if (!speedKmH.isFinite || speedKmH < 0.05) return '--';
  final perUnit = isKm ? speedKmH : speedKmH / kmPerMile;
  final text = perUnit.toStringAsFixed(1);
  return decimalSeparator == '.' ? text : text.replaceAll('.', decimalSeparator);
}

/// The unit printed after a [SpeedDisplay] value.
String speedUnit(SpeedDisplay mode, {required bool isKm}) => switch (mode) {
      SpeedDisplay.speed => isKm ? 'km/h' : 'mph',
      SpeedDisplay.pace => isKm ? '/km' : '/mi',
    };

/// [speedKmH] formatted for [mode], without the unit.
String formatSpeedOrPace(double speedKmH,
        {required bool isKm, required SpeedDisplay mode, String decimalSeparator = '.'}) =>
    switch (mode) {
      SpeedDisplay.speed => formatSpeed(speedKmH, isKm: isKm, decimalSeparator: decimalSeparator),
      SpeedDisplay.pace => formatPace(speedKmH, isKm: isKm),
    };

/// Pace as minutes'seconds" per km (or per mile when [isKm] is false), e.g.
/// 5'37". Returns --'--" below walking-crawl speeds, where pace is noise.
String formatPace(double speedKmH, {required bool isKm}) {
  if (!speedKmH.isFinite) return '--\'--"';
  final speedPerUnit = isKm ? speedKmH : speedKmH / kmPerMile;
  if (speedPerUnit < 1.0) return '--\'--"';
  final totalSeconds = (3600 / speedPerUnit).round();
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes\'${seconds.toString().padLeft(2, '0')}"';
}

/// mm:ss, or h:mm:ss from one hour.
String formatDuration(int totalSeconds) {
  if (totalSeconds < 0) totalSeconds = 0;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mmss = '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  return hours > 0 ? '$hours:$mmss' : mmss;
}

/// Parses a number the user typed, accepting either "." or "," as the
/// decimal separator (German, Spanish and Portuguese keyboards use ",").
/// Returns null for empty, malformed or non-finite input.
double? parseUserDouble(String input) {
  final text = input.trim().replaceAll(' ', '');
  if (text.isEmpty) return null;
  // "1.234,5" or "1,234.5": the last separator is the decimal one.
  final lastComma = text.lastIndexOf(',');
  final lastDot = text.lastIndexOf('.');
  final String normalized;
  if (lastComma > lastDot) {
    normalized = text.replaceAll('.', '').replaceAll(',', '.');
  } else {
    normalized = text.replaceAll(',', '');
  }
  final value = double.tryParse(normalized);
  return value != null && value.isFinite ? value : null;
}
