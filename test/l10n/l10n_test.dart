import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stride/features/profile/profile_labels.dart';
import 'package:stride/features/rewards/domain/badges.dart';
import 'package:stride/features/rewards/domain/rewards_engine.dart';
import 'package:stride/features/rewards/presentation/badge_labels.dart';
import 'package:stride/l10n/l10n.dart';

Map<String, dynamic> arb(String lang) =>
    jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync()) as Map<String, dynamic>;

Set<String> messageKeys(Map<String, dynamic> a) => {for (final k in a.keys) if (!k.startsWith('@')) k};

const translations = ['es', 'pt', 'de'];

/// Profile values as stored in the database and cloud (canonical English).
const storedProfileValues = [
  'Endurance', 'Weight Loss', 'Fun',
  'Beginner', 'Intermediate', 'Advanced',
  'Sedentary', 'Light', 'Active',
  'Male', 'Female', 'Other', 'Not specified',
];

Future<BuildContext> pumpLocale(WidgetTester tester, Locale locale) async {
  late BuildContext ctx;
  await tester.pumpWidget(MaterialApp(
    locale: locale,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: supportedAppLocales,
    home: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    }),
  ));
  return ctx;
}

void main() {
  final en = arb('en');
  final keys = messageKeys(en);

  group('ARB files', () {
    test('the template has messages', () {
      expect(keys.length, greaterThan(200));
    });

    for (final lang in translations) {
      group(lang, () {
        final other = arb(lang);

        test('declares its locale', () {
          expect(other['@@locale'], lang);
        });

        test('has exactly the English keys', () {
          final theirs = messageKeys(other)..remove('@@locale');
          expect(keys.difference(theirs), isEmpty, reason: 'missing in $lang');
          expect(theirs.difference(keys), isEmpty, reason: 'extra in $lang');
        });

        test('no message is empty', () {
          for (final k in keys) {
            expect((other[k] as String).trim(), isNotEmpty, reason: '$lang:$k');
          }
        });

        test('keeps every placeholder the English message uses', () {
          for (final k in keys) {
            final meta = en['@$k'];
            if (meta is! Map || meta['placeholders'] is! Map) continue;
            for (final name in (meta['placeholders'] as Map).keys) {
              final usedInEnglish = RegExp('\\{$name[,}]').hasMatch(en[k] as String);
              if (!usedInEnglish) continue;
              expect(RegExp('\\{$name[,}]').hasMatch(other[k] as String), isTrue,
                  reason: '$lang:$k lost {$name}');
            }
          }
        });

        test('plural messages stay plural, with an "other" case', () {
          for (final k in keys) {
            final source = en[k] as String;
            if (!source.contains(', plural,')) continue;
            final text = other[k] as String;
            expect(text, contains(', plural,'), reason: '$lang:$k');
            expect(text, contains('other{'), reason: '$lang:$k');
          }
        });

        test('braces are balanced', () {
          for (final k in keys) {
            final text = other[k] as String;
            var depth = 0;
            for (final ch in text.split('')) {
              if (ch == '{') depth++;
              if (ch == '}') depth--;
              expect(depth, greaterThanOrEqualTo(0), reason: '$lang:$k');
            }
            expect(depth, 0, reason: '$lang:$k');
          }
        });

        test('brand names are never translated', () {
          for (final k in keys) {
            for (final brand in ['Stride', 'Moops']) {
              if ((en[k] as String).contains(brand)) {
                expect(other[k] as String, contains(brand), reason: '$lang:$k');
              }
            }
          }
        });

        test('longer messages are actually translated', () {
          // The same as English on purpose: only placeholders and symbols
          // (pt writes "62%" like English), or a word the language keeps
          // (German Stride says "level" throughout).
          const sameByDesign = {
            'pt': {'breakdownZoneDetail'},
            'de': {'recapLevelChange'},
          };
          final untranslated = [
            for (final k in keys)
              if ((en[k] as String).length > 24 && en[k] == other[k] && !(sameByDesign[lang]?.contains(k) ?? false)) k,
          ];
          expect(untranslated, isEmpty);
        });
      });
    }
  });

  group('runtime', () {
    for (final locale in supportedAppLocales) {
      testWidgets('placeholders and plurals render in ${locale.toLanguageTag()}', (tester) async {
        final l10n = (await pumpLocale(tester, locale)).l10n;
        final outputs = <String>[
          for (final n in [0, 1, 2, 5, 21, 100]) ...[
            l10n.profileStatusPending(n),
            l10n.trackingStreakLabel(n),
            l10n.trackingWeekRuns(n),
            l10n.badgeHintStreak(n, n == 0 ? 1 : n),
          ],
          l10n.onboardingStepOf(3, 8),
          l10n.trackingLevelChip(4, 2, 14),
          l10n.progressTotalDistance('KM'),
          l10n.badgeHintBestRun('4.9', '5.0'),
          l10n.badgeHintTotal('9.9', '10.0'),
          l10n.rewardsXpToNext(20, 50, 3),
          l10n.rewardsMaxLevel(64000),
          l10n.celebrationLevelTitle(7),
          l10n.aboutVersion('1.0.2'),
          l10n.authConfirmPasswordFor('runner@example.com'),
          l10n.authResetLinkSent('runner@example.com'),
        ];
        for (final text in outputs) {
          expect(text.trim(), isNotEmpty);
          // An unfilled placeholder or broken ICU would leak braces.
          expect(text, isNot(contains('{')));
          expect(text, isNot(contains('}')));
        }
        expect(l10n.profileStatusPending(5), contains('5'));
        expect(l10n.trackingLevelChip(4, 2, 14), allOf(contains('4'), contains('2'), contains('14')));
        expect(l10n.authResetLinkSent('runner@example.com'), contains('runner@example.com'));
      });
    }

    testWidgets('a device in Portugal or Mexico still gets a supported language', (tester) async {
      expect((await pumpLocale(tester, const Locale('pt', 'PT'))).l10n.localeName, 'pt');
      expect((await pumpLocale(tester, const Locale('es', 'MX'))).l10n.localeName, 'es');
      expect((await pumpLocale(tester, const Locale('de', 'AT'))).l10n.localeName, 'de');
    });

    testWidgets('an unsupported language falls back to English', (tester) async {
      final ctx = await pumpLocale(tester, const Locale('ja'));
      expect(ctx.l10n.localeName, 'en');
    });
  });

  group('number and date formatting', () {
    testWidgets('decimals follow the locale', (tester) async {
      var ctx = await pumpLocale(tester, const Locale('en'));
      expect(ctx.fixed(2.5, 2), '2.50');
      expect(ctx.decimalSeparator, '.');
      for (final locale in const [Locale('es'), Locale('pt', 'BR'), Locale('de')]) {
        ctx = await pumpLocale(tester, locale);
        expect(ctx.fixed(2.5, 2), '2,50', reason: locale.toLanguageTag());
        expect(ctx.fixed(1234.5, 1), '1234,5', reason: 'no grouping, stays compact');
        expect(ctx.fixed(-0.04, 1), '-0,0');
      }
    });

    testWidgets('month names are localized', (tester) async {
      final date = DateTime(2026, 12, 17, 18, 5);
      expect((await pumpLocale(tester, const Locale('en'))).shortMonth(date), 'Dec');
      expect((await pumpLocale(tester, const Locale('de'))).shortMonth(date).toLowerCase(), startsWith('dez'));
      expect((await pumpLocale(tester, const Locale('es'))).shortMonth(date).toLowerCase(), startsWith('dic'));
      expect((await pumpLocale(tester, const Locale('pt', 'BR'))).shortMonth(date).toLowerCase(), startsWith('dez'));
      expect((await pumpLocale(tester, const Locale('de'))).clockTime(date), '18:05');
    });
  });

  group('profile value labels', () {
    for (final locale in supportedAppLocales) {
      testWidgets('every stored value has a label in ${locale.toLanguageTag()}', (tester) async {
        final l10n = (await pumpLocale(tester, locale)).l10n;
        final labels = {for (final v in storedProfileValues) v: profileValueLabel(l10n, v)};
        for (final e in labels.entries) {
          expect(e.value.trim(), isNotEmpty, reason: e.key);
        }
        // Distinct values must never collapse to the same label.
        expect(labels.values.toSet(), hasLength(storedProfileValues.length));
      });
    }

    testWidgets('German shows German, but stored values are untouched', (tester) async {
      final l10n = (await pumpLocale(tester, const Locale('de'))).l10n;
      expect(profileValueLabel(l10n, 'Beginner'), isNot('Beginner'));
      expect(profileValueLabel(l10n, 'Female'), isNot('Female'));
    });

    testWidgets('case and spacing variants match; unknown values pass through', (tester) async {
      final l10n = (await pumpLocale(tester, const Locale('es'))).l10n;
      expect(profileValueLabel(l10n, ' weight loss '), profileValueLabel(l10n, 'Weight Loss'));
      expect(profileValueLabel(l10n, 'Parkour'), 'Parkour');
      expect(profileValueLabel(l10n, ''), '');
    });
  });

  group('badge labels', () {
    for (final locale in supportedAppLocales) {
      testWidgets('every badge has a distinct title and a description in ${locale.toLanguageTag()}',
          (tester) async {
        final l10n = (await pumpLocale(tester, locale)).l10n;
        final titles = {for (final id in BadgeId.values) badgeTitle(l10n, id)};
        expect(titles, hasLength(BadgeId.values.length));
        for (final id in BadgeId.values) {
          expect(badgeDescription(l10n, id).trim(), isNotEmpty, reason: id.name);
        }
      });
    }

    testWidgets('locked-badge hints round down and use the locale separator', (tester) async {
      final ctx = await pumpLocale(tester, const Locale('de'));
      final snapshot = RewardsEngine.compute(const [], DateTime(2026, 12, 17));
      for (final p in snapshot.locked) {
        expect(badgeHint(ctx, p).trim(), isNotEmpty, reason: p.id.name);
      }
      const nearlyTen = BadgeProgress(BadgeId.total10, 0.999, '9.9 / 10.0 km', current: 9990, target: 10000);
      final hint = badgeHint(ctx, nearlyTen);
      expect(hint, contains('9,9'));
      expect(hint, contains('10,0'));
      expect(hint, isNot(contains('10,0 / 10,0')));
    });
  });
}
