import 'package:flutter/material.dart';
import 'package:stride/features/review/review_prompt.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:stride/l10n/l10n.dart';
import 'firebase_options.dart';

import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/theme_provider.dart';
import 'package:stride/features/splash/splash_screen.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (e) {
    // Everything (auth, sync, crash reporting) depends on Firebase; show a
    // way out instead of a blank screen.
    debugPrint('Firebase init failed: $e');
    runApp(const _StartupErrorApp());
    return;
  }
  await _setUpCrashReporting();
  await _setUpAppCheck();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final prefs = await SharedPreferences.getInstance();
  await migrateUnitsToProfile(prefs);
  await migrateSpokenUpdatesDefault(prefs);
  // The review prompt waits a couple of days after install.
  await ReviewPrompter(prefs).markFirstSeen(DateTime.now());

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: const MyApp(),
    ),
  );
}

/// Release builds report crashes to Crashlytics; debug builds keep the
/// normal console output and send nothing.
Future<void> _setUpCrashReporting() async {
  await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(!kDebugMode);
  if (kDebugMode) return;
  FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterFatalError;
  PlatformDispatcher.instance.onError = (error, stack) {
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    return true;
  };
}

/// Attests that Firestore/Auth requests come from the real app. Has no
/// effect until enforcement is turned on in the Firebase console; debug
/// builds use the debug provider (register its token in the console).
Future<void> _setUpAppCheck() async {
  try {
    await FirebaseAppCheck.instance.activate(
      providerAndroid: kDebugMode ? const AndroidDebugProvider() : const AndroidPlayIntegrityProvider(),
      providerApple:
          kDebugMode ? const AppleDebugProvider() : const AppleAppAttestWithDeviceCheckFallbackProvider(),
    );
  } catch (e) {
    // Never block startup on attestation; enforcement (if on) will reject
    // requests and sync will retry later.
    debugPrint('App Check activation failed: $e');
  }
}

class MyApp extends ConsumerWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    // Created eagerly so its login listener exists before anyone signs in.
    ref.watch(syncEngineProvider);

    return MaterialApp(
      title: 'Stride by Moops',
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      // Null follows the phone's language; Settings can pick one.
      locale: ref.watch(appLanguageProvider),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: supportedAppLocales,
      home: const SplashScreen(),
    );
  }
}

class _StartupErrorApp extends StatelessWidget {
  const _StartupErrorApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: AppTheme.lightTheme,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: supportedAppLocales,
      // Builder: the localizations live below MaterialApp, not in this context.
      home: Builder(
        builder: (context) => Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    context.l10n.startupErrorTitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    context.l10n.startupErrorBody,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  FilledButton(onPressed: main, child: Text(context.l10n.commonTryAgain)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
