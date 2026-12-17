/// Energy estimates, shared by live tracking and imported runs so both give
/// the same answer for the same effort.
///
/// ACSM walking (under 8 km/h) or running equation at 0% grade gives METs
/// from speed; kcal = (Mifflin-St Jeor BMR / 1440) × METs × minutes. Linear
/// in time at a steady speed by design: fatigue drift and post-exercise burn
/// are small and need heart-rate data. An estimate, roughly ±20%.
library;

class BodyProfile {
  final double weightKg;
  final double heightCm;
  final int age;
  final String gender;

  const BodyProfile({this.weightKg = 70, this.heightCm = 170, this.age = 25, this.gender = 'Male'});

  /// Mifflin-St Jeor resting energy, kcal per day.
  double get bmr => gender.toLowerCase() == 'female'
      ? (10 * weightKg) + (6.25 * heightCm) - (5 * age) - 161
      : (10 * weightKg) + (6.25 * heightCm) - (5 * age) + 5;
}

/// Calories for [seconds] of moving at [speedKmH]. Zero when not moving.
double activityCalories({required double speedKmH, required double seconds, required BodyProfile body}) {
  if (!speedKmH.isFinite || speedKmH <= 0 || seconds <= 0) return 0;
  final speedMMin = speedKmH * 16.67; // km/h to m/min
  final vo2 = speedKmH >= 8.0 ? (0.2 * speedMMin) + 3.5 : (0.1 * speedMMin) + 3.5;
  final mets = vo2 / 3.5;
  return (body.bmr / 1440.0) * mets * (seconds / 60.0);
}
