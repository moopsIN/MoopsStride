import 'package:stride/l10n/l10n.dart';

/// Localized display label for a stored profile value (goal, experience,
/// activity level or gender). Unknown or empty values are returned as-is.
///
/// The stored values themselves are canonical English ('Endurance',
/// 'Weight Loss', 'Female', 'Not specified', ...) and must never be
/// translated: calorie maths and existing cloud data depend on them.
String profileValueLabel(AppLocalizations l10n, String value) {
  switch (value.trim().toLowerCase()) {
    // Goals
    case 'endurance':
      return l10n.profileOptionEndurance;
    case 'weight loss':
      return l10n.profileOptionWeightLoss;
    case 'fun':
      return l10n.profileOptionFun;
    // Experience
    case 'beginner':
      return l10n.profileOptionBeginner;
    case 'intermediate':
      return l10n.profileOptionIntermediate;
    case 'advanced':
      return l10n.profileOptionAdvanced;
    // Activity level
    case 'sedentary':
      return l10n.profileOptionSedentary;
    case 'light':
      return l10n.profileOptionLight;
    case 'active':
      return l10n.profileOptionActive;
    // Gender
    case 'male':
      return l10n.profileOptionMale;
    case 'female':
      return l10n.profileOptionFemale;
    case 'other':
      return l10n.profileOptionOther;
    case 'not specified':
      return l10n.profileOptionNotSpecified;
    default:
      return value;
  }
}
