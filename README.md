<p align="center">
  <img src="assets/brand/moop.svg" alt="Moop, the Moops mascot" width="140">
</p>

<h1 align="center">stride</h1>

<p align="center">
  <strong>A cute, offline-first running tracker by <a href="https://moops.in">Moops</a>.</strong><br>
  Your runs live on your phone. Sign in only if you want them backed up.
</p>

<p align="center">
  <a href="https://play.google.com/store/apps/details?id=in.moops.stride">
    <img src="https://play.google.com/intl/en_us/badges/static/images/badges/en_badge_web_generic.png" alt="Get it on Google Play" height="80">
  </a>
</p>

<p align="center">
  <img src="screenshots/featured.png" width="800" alt="Moop running across a hillside">
</p>

---

## What it does

- **Track runs and walks** with live distance, time, steps and your choice of speed (km/h, mph) or pace (min/km, min/mi). Slow outings are saved as walks automatically.
- **Keeps tracking with the screen locked.** GPS runs through a small native foreground service (Kotlin and Swift), using only "while in use" location. If the phone closes the app mid-run, the run is restored as paused the next time you open it.
- **Simple, safe controls.** While running there's only a pause button. To finish, pause and then press and hold.
- **Run summaries** with the route on a map, average speed or pace, calories, steps and per-km (or per-mile) splits. Share the card as an image.
- **Progress:** streaks, weekly totals, personal records (longest run, fastest 5K), a recent-runs chart and full history. Deleting a run can be undone.
- **Rewards:** 14 badges, XP and levels, and **Moop**, the Moops mascot, who grows from a sprout to a flower to a crowned champion as you level up.
- **Works without an account.** Everything is stored locally in SQLite. Signing in (Google or email) adds cloud backup and sync to Firestore, including your profile and unit preference.
- **Four languages:** English, Spanish (neutral), Portuguese (Brazil) and German, with localized numbers, dates and decimal commas.

## Design

Stride uses cute neo-brutalism: flat pastel blocks, 2.5 px ink outlines, hard offset shadows and rounded corners. Each card has one colour, and everything sits on a single spacing grid.

| | |
|---|---|
| Palette | Moops brand colours from [moops.in](https://moops.in): cream, ink, olive green, butter, blush, sky, sage. A matching dark theme is included. |
| Type | **Fraunces** for display, **Geist** for UI, **Geist Mono** for labels and numbers. All three are bundled, so no network is needed. |
| Mascot | Moop is a Flutter `CustomPainter` built from the same geometry as the website's SVG. It has moods (idle, happy, excited, sleepy, shocked), breathes, blinks, and has a running cycle. See `lib/core/widgets/moop.dart`. |
| Tokens | `lib/theme/app_theme.dart` (`StrideColors`, `Brutal`), with components in `lib/theme/brutal_card.dart`. |

## Screenshots

<p align="center">
  <img src="screenshots/play-store/en-US/05_run_summary.png" width="160" alt="Run summary with route map">
  <img src="screenshots/play-store/en-US/04_live_run.png" width="160" alt="Live run">
  <img src="screenshots/play-store/en-US/06_celebration.png" width="160" alt="Level-up celebration">
  <img src="screenshots/play-store/en-US/07_progress.png" width="160" alt="Progress">
</p>
<p align="center">
  <img src="screenshots/play-store/en-US/08_badges.png" width="160" alt="Badges">
  <img src="screenshots/play-store/en-US/03_home.png" width="160" alt="Home screen">
  <img src="screenshots/play-store/en-US/02_onboarding_goal.png" width="160" alt="Onboarding: goal">
  <img src="screenshots/play-store/en-US/01_splash.png" width="160" alt="Splash">
</p>

<p align="center"><sub>Captured on a Motorola edge 70 with made-up runs. Play Store sets for every language are in <code>screenshots/play-store</code>.</sub></p>

## Tech stack

| Area | Choice |
|---|---|
| App | Flutter (Android, iOS), Riverpod 3 |
| Local data | `sqflite`, offline-first; the cloud is optional |
| Cloud | Firebase Auth (Google, email), Cloud Firestore, App Check, Crashlytics |
| Location | Custom native bridge (`StrideLocationService` on Android, `CLLocationManager` on iOS) |
| Maps | `flutter_map` with MapTiler tiles |
| Steps | `pedometer` |
| Languages | `flutter gen-l10n`, strings in `lib/l10n/*.arb` |
| Charts and motion | `fl_chart`, `flutter_animate` |

### How sync works

- **Local first.** Every change is written to SQLite first and marked `synced = 0`.
- **Push.** Changes are uploaded in chunks under Firestore's batch limit. A record the server rejects is retried on its own, so one bad run can't block the others. Routes too large for a Firestore document are thinned for the cloud copy. If the device is offline, the upload times out and is retried later.
- **Pull.** Data is read from the server, never from Firestore's cache, and merged into SQLite:
  - Automatic syncs download only runs changed since the last pull. A full download runs at most once a day, at sign-in and from **Settings → Sync now**, and also notices runs wiped from another device.
  - Changes still waiting to upload win over the cloud copy.
  - Deleted runs are kept as deletion markers so other devices drop them too; markers older than 30 days are cleaned up.
  - For the profile, the most recently edited copy wins, on both push and pull.
- **When it runs.** On app start, when the app returns to the foreground (at most every 10 minutes), at sign-in, and from **Settings → Sync now**.
- **Security rules.** `firestore.rules` lets each user read and write only documents of the exact shape the app produces, and only their own.

## Getting started

**Requirements:** Flutter 3.44 or newer (Dart 3.12), plus Xcode or Android Studio for device builds.

1. **Clone and install.**
   ```bash
   git clone https://github.com/moopsIN/MoopsStride.git
   cd MoopsStride
   flutter pub get   # also generates the translations
   ```
2. **Add your MapTiler key.** Create `lib/core/config/secrets.dart`. It is gitignored.
   ```dart
   class Secrets {
     static const String mapTilerKey = 'YOUR_MAPTILER_KEY';
   }
   ```
3. **Firebase.** The repo includes config for the Moops project. To use your own project, run `flutterfire configure`, enable Google and Email/Password sign-in, create a Firestore database, and deploy the rules:
   ```bash
   firebase deploy --only firestore:rules
   ```
4. **Run it.**
   ```bash
   flutter run
   ```

## Tests

```bash
flutter test
```

- **Unit tests** cover the tracking logic (driven by fake GPS, a fake step counter and fake time: pause gaps, run recovery, location loss), the sync engine against `fake_cloud_firestore` (including edge cases such as malformed cloud data), the database, splits, formatting and rewards.
- **Translation tests** check that every language has the same keys, placeholders and plurals as English, and that each plural renders.
- **Screen tests** render every screen in all four languages (plus dark mode), both speed modes and a 320 px phone, with real fonts. They fail on any layout overflow or framework error.
- **CI** runs `flutter analyze` and `flutter test` on every push (`.github/workflows/ci.yml`).
- **Design snapshots.** Set `STRIDE_SHOTS` to save each rendered screen as a PNG:
  ```bash
  STRIDE_SHOTS=/tmp/shots flutter test test/screens
  ```

### Store screenshots

With one Android phone connected over USB:

```bash
python3 tool/store_screenshots.py            # all frames, all languages
python3 tool/store_screenshots.py --only 04_live_run
```

This stages the app with made-up runs and captures real device frames at 1080x1920 into `screenshots/play-store/<language>/`. The phone's display and screen settings are restored and the test build is uninstalled afterwards.

## Project layout

```
lib/
  core/        database, shared widgets (Moop, buttons, headers), utils
  features/    auth · onboarding · tracking · progress · rewards · profile · sync · splash
  l10n/        translations (app_en/es/pt/de.arb)
  theme/       design tokens, ThemeData, brutal components
assets/
  brand/       Moop SVG (used in this README)
  fonts/       Fraunces, Geist, Geist Mono (+ OFL licences)
test/          unit, translation and screen tests (helpers/ has the harness)
integration_test/  on-device store screenshot staging
tool/          store screenshot capture script
```

## License

Code: [MIT](LICENSE) © 2026 Moops Design. Fonts: SIL Open Font License (see `assets/fonts`). Moop and the Moops name and brand belong to Moops Design.
