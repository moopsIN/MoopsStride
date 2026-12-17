import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart';
import 'package:stride/l10n/generated/app_localizations.dart';

export 'package:stride/l10n/generated/app_localizations.dart';

/// Languages the app ships. Spanish is neutral (no region); Portuguese is
/// written for Brazil and also serves other Portuguese locales.
const supportedAppLocales = [Locale('en'), Locale('es'), Locale('pt', 'BR'), Locale('de')];

const List<LocalizationsDelegate<dynamic>> appLocalizationsDelegates = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

extension L10nContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);

  String get _localeTag => Localizations.localeOf(this).toString();

  /// "." in English, "," in Spanish, Portuguese and German.
  String get decimalSeparator => NumberFormat.decimalPattern(_localeTag).symbols.DECIMAL_SEP;

  /// [value] with exactly [digits] decimals in the current locale's style,
  /// e.g. 2.50 (en) or 2,50 (de). No thousands grouping, so it stays compact.
  String fixed(num value, int digits) {
    final text = value.toStringAsFixed(digits);
    final sep = decimalSeparator;
    return sep == '.' ? text : text.replaceAll('.', sep);
  }

  /// Short month name for [date], e.g. "Dec" / "dic" / "dez" / "Dez".
  String shortMonth(DateTime date) => DateFormat.MMM(_localeTag).format(date);

  /// Medium date, e.g. "Dec 17, 2026" / "17 dic 2026".
  String mediumDate(DateTime date) => DateFormat.yMMMd(_localeTag).format(date);

  /// Clock time in the locale's style, e.g. "6:05 PM" / "18:05".
  String clockTime(DateTime date) => DateFormat.jm(_localeTag).format(date);
}
