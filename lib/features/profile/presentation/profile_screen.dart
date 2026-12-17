import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:stride/features/rewards/providers/rewards_provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/features/progress/presentation/weekly_goal_sheet.dart';
import 'package:stride/features/gpx/presentation/gpx_import_flow.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/core/widgets/screen_header.dart';
import 'package:stride/theme/theme_provider.dart';
import 'package:stride/features/auth/providers/auth_provider.dart';
import 'package:stride/features/auth/presentation/auth_screen.dart';
import 'package:stride/features/profile/presentation/edit_profile_screen.dart';
import 'package:stride/features/profile/presentation/about_screen.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/features/profile/profile_labels.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/sync/presentation/sync_prompt_screen.dart' show syncErrorText;
import 'package:stride/features/progress/providers/progress_provider.dart';
import 'package:stride/features/onboarding/providers/onboarding_provider.dart';
import 'package:stride/features/tracking/providers/tracking_provider.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _isSyncing = false;
  bool _isDeleting = false;

  Future<void> _handleSyncNow() async {
    setState(() => _isSyncing = true);
    final ok = await ref.read(syncEngineProvider).fullSync(force: true);
    if (!mounted) return;
    setState(() => _isSyncing = false);
    ref.invalidate(pendingSyncCountProvider);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok ? context.l10n.profileSyncDone : context.l10n.profileSyncFailed),
      behavior: SnackBarBehavior.floating,
    ));
  }

  /// A run in progress holds a foreground location service and in-memory
  /// state that would leak into the next account.
  bool _blockIfRunInProgress() {
    final status = ref.read(trackingProvider).status;
    if (status != TrackingStatus.active && status != TrackingStatus.paused) return false;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(context.l10n.profileFinishRunFirst),
      behavior: SnackBarBehavior.floating,
    ));
    return true;
  }

  Future<void> _handleSignOut() async {
    if (_blockIfRunInProgress()) return;

    final success = await ref.read(syncEngineProvider).syncUnsyncedActivities();
    if (!success && mounted) {
      ref.invalidate(pendingSyncCountProvider);
      final pending = await ref.read(pendingSyncCountProvider.future);
      if (!mounted) return;
      if (pending > 0) {
        final shouldForce = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(ctx.l10n.profileUnsyncedTitle),
            content: Text(ctx.l10n.profileUnsyncedBody),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.l10n.commonCancel)),
              TextButton(
                onPressed: () {
                  Navigator.of(ctx).pop(false);
                  _handleSignOut(); // try again
                },
                child: Text(ctx.l10n.commonTryAgain),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(ctx.l10n.profileLogoutAnyway, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        );

        if (shouldForce != true) return;
      }
    }

    await ref.read(authProvider.notifier).signOut();
    await _clearLocalSessionAndExit();
  }

  Future<void> _handleDeleteAccount() async {
    if (_blockIfRunInProgress()) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.profileDeleteTitle),
        content: Text(ctx.l10n.profileDeleteBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.l10n.commonCancel)),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.l10n.profileDeleteConfirm, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final auth = ref.read(authProvider.notifier);
    final user = ref.read(authProvider);
    if (user == null) return;

    String? password;
    if (!auth.usesGoogle) {
      password = await _askPassword();
      if (password == null) return;
    }

    setState(() => _isDeleting = true);
    try {
      if (!await auth.reauthenticate(password: password)) return;
      await ref.read(syncEngineProvider).wipeCloudData(user.uid);
      await auth.deleteAccount();
    } catch (e) {
      if (mounted) {
        final message = switch (e) {
          SyncException(:final error) => syncErrorText(context.l10n, error),
          FirebaseAuthException(code: 'invalid-credential' || 'wrong-password') =>
            context.l10n.profileErrorWrongPassword,
          FirebaseAuthException(code: 'network-request-failed') =>
            context.l10n.profileErrorNoConnection,
          _ => context.l10n.profileErrorDeleteFailed,
        };
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ));
      }
      return;
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }

    await _clearLocalSessionAndExit();
  }

  Future<String?> _askPassword() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.profilePasswordTitle),
        content: TextField(
          controller: controller,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(labelText: ctx.l10n.profilePasswordLabel),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(ctx.l10n.commonCancel)),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: Text(ctx.l10n.commonContinue),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  /// Removes everything the previous user left on this device, in storage and
  /// in memory, then restarts at the auth screen with a fresh navigation stack.
  Future<void> _clearLocalSessionAndExit() async {
    await LocalDatabase.instance.clearDatabase();
    await ref.read(syncEngineProvider).resetSyncState();
    // Celebrated-badge memory belongs to the account that just left.
    await ref.read(rewardsSeenStoreProvider).clear();
    try {
      final shared = File('${(await getTemporaryDirectory()).path}/stride_run_summary.png');
      if (await shared.exists()) await shared.delete();
    } catch (_) {}

    ref.invalidate(progressProvider);
    ref.invalidate(profileProvider);
    ref.invalidate(onboardingProvider);
    ref.invalidate(pendingSyncCountProvider);
    ref.read(trackingProvider.notifier).reset();

    if (mounted) {
      // The settings route sits on top of the home screen; replacing only it
      // left a signed-out home screen one back-press away.
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AuthScreen()),
        (_) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final themeMode = ref.watch(themeModeProvider);
    final user = ref.watch(authProvider);
    final profileState = ref.watch(profileProvider);
    final isGuest = user == null;
    final isKm = ref.watch(isKmProvider);
    final isKg = ref.watch(isKgProvider);
    final l10n = context.l10n;

    final status = isGuest
        ? l10n.profileStatusGuest
        : switch (ref.watch(pendingSyncCountProvider).value) {
            null || 0 => l10n.profileStatusSynced,
            final int n => l10n.profileStatusPending(n),
          };

    return Scaffold(
      body: NotebookBackground(
        seed: 8,
        child: SafeArea(
          child: Column(
            children: [
              ScreenHeader(title: l10n.profileTitle),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 16, 28),
                  children: [
                    // Identity
                    BrutalCard(
                      color: c.sage,
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Container(
                            width: 64,
                            height: 64,
                            decoration: Brutal.box(c, color: c.surface, radius: 32, shadow: 0),
                            child: const Center(child: Moop(size: 44)),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isGuest ? l10n.profileGuestName : (user.email ?? l10n.profileDefaultName),
                                  style: text.headlineSmall?.copyWith(color: c.onPastel),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Text(status, style: text.bodyMedium?.copyWith(color: c.onPastel)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
  
                    _Section(
                      label: l10n.profileAboutYou,
                      trailing: _SmallButton(
                        label: l10n.profileEdit,
                        icon: Icons.edit_rounded,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const EditProfileScreen()),
                        ),
                      ),
                    ),
                    profileState.when(
                      data: (p) => BrutalCard(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                        child: Column(
                          children: [
                            _DetailRow(icon: Icons.flag_rounded, label: l10n.profileGoal, value: profileValueLabel(l10n, p.goal)),
                            _DetailRow(icon: Icons.trending_up_rounded, label: l10n.profileExperience, value: profileValueLabel(l10n, p.experienceLevel)),
                            _DetailRow(icon: Icons.bolt_rounded, label: l10n.profileActivity, value: profileValueLabel(l10n, p.activityLevel)),
                            _DetailRow(icon: Icons.person_outline_rounded, label: l10n.profileGender, value: profileValueLabel(l10n, p.gender)),
                            _DetailRow(icon: Icons.cake_rounded, label: l10n.profileAge, value: l10n.profileAgeValue(p.age)),
                            _DetailRow(
                              icon: Icons.height_rounded,
                              label: l10n.profileHeight,
                              value: '${p.height.toStringAsFixed(0)} cm (${formatHeightToFtIn(p.height)})',
                            ),
                            _DetailRow(
                              icon: Icons.monitor_weight_rounded,
                              label: l10n.profileWeight,
                              value: isKg
                                  ? '${context.fixed(p.weight, 1)} kg'
                                  : '${context.fixed(kgToLbs(p.weight), 1)} lbs',
                              last: true,
                            ),
                          ],
                        ),
                      ),
                      loading: () => const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                      error: (err, stack) => Text(l10n.profileLoadError, style: text.bodyMedium),
                    ),
  
                    _Section(label: l10n.profilePreferences),
                    BrutalCard(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      // Switch tiles paint ripples on the nearest Material, which
                      // the card's colour would otherwise hide.
                      child: Material(
                        type: MaterialType.transparency,
                        child: Column(
                        children: [
                          _SwitchRow(
                            title: l10n.profileDistanceTitle,
                            subtitle: isKm ? l10n.profileDistanceKm : l10n.profileDistanceMiles,
                            value: isKm,
                            onChanged: (v) => ref.read(isKmProvider.notifier).setKm(v),
                          ),
                          _SwitchRow(
                            title: l10n.profileWeightTitle,
                            subtitle: isKg ? l10n.profileWeightKg : l10n.profileWeightLbs,
                            value: isKg,
                            onChanged: (v) => ref.read(isKgProvider.notifier).setKg(v),
                          ),
                          _SwitchRow(
                            title: l10n.profileSpokenUpdatesTitle,
                            subtitle: l10n.profileSpokenUpdatesSubtitle,
                            value: ref.watch(spokenUpdatesProvider),
                            onChanged: (v) => ref.read(spokenUpdatesProvider.notifier).set(v),
                          ),
                          if (ref.watch(spokenUpdatesProvider))
                            _SwitchRow(
                              title: l10n.profileSpokenHeadphonesTitle,
                              subtitle: l10n.profileSpokenHeadphonesSubtitle,
                              value: ref.watch(spokenHeadphonesOnlyProvider),
                              onChanged: (v) => ref.read(spokenHeadphonesOnlyProvider.notifier).set(v),
                            ),
                          _SwitchRow(
                            title: l10n.profileAutoPauseTitle,
                            subtitle: l10n.profileAutoPauseSubtitle,
                            value: ref.watch(autoPauseProvider),
                            onChanged: (v) => ref.read(autoPauseProvider.notifier).set(v),
                          ),
                          _SpeedRow(
                            mode: ref.watch(speedDisplayProvider),
                            isKm: isKm,
                            onChanged: (m) => ref.read(speedDisplayProvider.notifier).set(m),
                          ),
                          _ThemeRow(
                            mode: themeMode,
                            onChanged: (m) => ref.read(themeModeProvider.notifier).setMode(m),
                          ),
                          _LanguageRow(
                            chosen: ref.watch(appLanguageProvider),
                            onChanged: (l) => ref.read(appLanguageProvider.notifier).set(l),
                          ),
                        ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _ActionRow(
                      icon: Icons.flag_rounded,
                      label: switch (ref.watch(profileProvider).value?.weeklyGoalMeters) {
                        null => l10n.profileWeeklyGoalNone,
                        final goal => l10n.profileWeeklyGoalValue(
                            goalValueText(context, goal, isKm: isKm), isKm ? 'km' : 'mi'),
                      },
                      onTap: () => showWeeklyGoalSheet(context),
                    ),
                    _ActionRow(
                      icon: Icons.upload_file_rounded,
                      label: l10n.gpxImportAction,
                      onTap: () => pickAndImportGpx(context, ref),
                    ),
  
                    _Section(label: l10n.profileAccount),
                    if (!isGuest)
                      _ActionRow(
                        icon: Icons.cloud_sync_rounded,
                        label: l10n.profileSyncNow,
                        color: c.sky,
                        busy: _isSyncing,
                        onTap: _isSyncing ? null : _handleSyncNow,
                      ),
                    _ActionRow(
                      icon: Icons.info_outline_rounded,
                      label: l10n.profileAbout,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const AboutScreen()),
                      ),
                    ),
                    _ActionRow(
                      icon: isGuest ? Icons.login_rounded : Icons.logout_rounded,
                      label: isGuest ? l10n.profileSignInBackup : l10n.profileSignOut,
                      color: isGuest ? c.butter : null,
                      onTap: () async {
                        if (isGuest) {
                          Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AuthScreen()));
                        } else {
                          await _handleSignOut();
                        }
                      },
                    ),
                    if (!isGuest)
                      _ActionRow(
                        icon: Icons.delete_forever_rounded,
                        label: l10n.profileDeleteAccount,
                        color: c.blush,
                        busy: _isDeleting,
                        onTap: _isDeleting ? null : _handleDeleteAccount,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final String label;
  final Widget? trailing;
  const _Section({required this.label, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Row(
        children: [
          Expanded(child: Text(label, style: Theme.of(context).textTheme.labelSmall)),
          ?trailing,
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final bool last;

  const _DetailRow({required this.icon, required this.label, required this.value, this.last = false});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: BoxDecoration(
        border: last ? null : Border(bottom: BorderSide(color: c.outline.withValues(alpha: 0.12), width: 1.5)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: c.ink),
          const SizedBox(width: 12),
          Text(label, style: text.bodyMedium),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value.isNotEmpty ? value : '—',
              textAlign: TextAlign.right,
              style: text.titleMedium,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Speed (km/h, mph) or pace (time per km/mi) on the run screens.
class _SpeedRow extends StatelessWidget {
  final SpeedDisplay mode;
  final bool isKm;
  final ValueChanged<SpeedDisplay> onChanged;

  const _SpeedRow({required this.mode, required this.isKm, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final speedUnitLabel = speedUnit(SpeedDisplay.speed, isKm: isKm);
    final paceUnitLabel = 'min${speedUnit(SpeedDisplay.pace, isKm: isKm)}';
    final speedExample = '${context.fixed(10, 1)} $speedUnitLabel';
    final paceExample = '6\'00" $paceUnitLabel';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.profileSpeedTitle, style: text.titleMedium),
          const SizedBox(height: 2),
          Text(
            mode == SpeedDisplay.speed
                ? l10n.profileSpeedHint(speedExample)
                : (isKm ? l10n.profilePaceHintKm(paceExample) : l10n.profilePaceHintMi(paceExample)),
            style: text.bodySmall,
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<SpeedDisplay>(
              segments: [
                ButtonSegment(value: SpeedDisplay.speed, label: Text(l10n.profileSpeedOption(speedUnitLabel)), icon: const Icon(Icons.speed_rounded)),
                ButtonSegment(value: SpeedDisplay.pace, label: Text(l10n.profilePaceOption(paceUnitLabel)), icon: const Icon(Icons.timer_outlined)),
              ],
              selected: {mode},
              onSelectionChanged: (s) => onChanged(s.first),
              showSelectedIcon: false,
            ),
          ),
        ],
      ),
    );
  }
}

/// Appearance: follow the device (default), or force light or dark.
class _ThemeRow extends StatelessWidget {
  final ThemeMode mode;
  final ValueChanged<ThemeMode> onChanged;

  const _ThemeRow({required this.mode, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.profileAppearance, style: text.titleMedium),
          const SizedBox(height: 2),
          Text(
            mode == ThemeMode.system ? l10n.profileThemeSystemHint : l10n.profileThemeOverrideHint,
            style: text.bodySmall,
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(value: ThemeMode.system, label: Text(l10n.profileThemeSystem), icon: const Icon(Icons.phone_android_rounded)),
                ButtonSegment(value: ThemeMode.light, label: Text(l10n.profileThemeLight), icon: const Icon(Icons.light_mode_rounded)),
                ButtonSegment(value: ThemeMode.dark, label: Text(l10n.profileThemeDark), icon: const Icon(Icons.dark_mode_rounded)),
              ],
              selected: {mode},
              onSelectionChanged: (s) => onChanged(s.first),
              showSelectedIcon: false,
            ),
          ),
        ],
      ),
    );
  }
}

/// Each language written in itself, so anyone can find their own.
const _languageNames = {'en': 'English', 'es': 'Español', 'pt': 'Português (Brasil)', 'de': 'Deutsch'};

/// The app's language: the phone's (default) or one of the app's languages.
class _LanguageRow extends StatelessWidget {
  final Locale? chosen;
  final ValueChanged<Locale?> onChanged;

  const _LanguageRow({required this.chosen, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final c = context.stride;
    final inUse = _languageNames[Localizations.localeOf(context).languageCode] ?? 'English';
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: Icon(Icons.translate_rounded, color: c.ink),
      title: Text(l10n.profileLanguageTitle),
      subtitle: Text(chosen == null ? l10n.profileLanguageSystemCurrent(inUse) : _languageNames[chosen!.languageCode]!),
      trailing: Icon(Icons.arrow_forward_rounded, color: c.ink, size: 20),
      onTap: () => _pick(context),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final l10n = context.l10n;
    // Sentinel for "phone language", since null means "dismissed".
    const phone = Locale('und');
    final picked = await showModalBottomSheet<Locale>(
      context: context,
      builder: (ctx) => SafeArea(
        child: RadioGroup<Locale>(
          groupValue: chosen ?? phone,
          onChanged: (l) => Navigator.of(ctx).pop(l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(l10n.profileLanguageTitle, style: Theme.of(ctx).textTheme.headlineSmall),
                ),
              ),
              RadioListTile<Locale>(value: phone, title: Text(l10n.profileLanguageSystem)),
              for (final entry in AppLanguageNotifier.choices.entries)
                RadioListTile<Locale>(value: entry.value, title: Text(_languageNames[entry.key]!)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (picked == null) return;
    onChanged(picked == phone ? null : picked);
  }
}

class _SwitchRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SwitchRow({required this.title, required this.value, required this.onChanged, this.subtitle});

  @override
  Widget build(BuildContext context) {
    return SwitchListTile.adaptive(
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
      value: value,
      onChanged: onChanged,
      activeTrackColor: context.stride.brand,
    );
  }
}

class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;
  final bool busy;
  final VoidCallback? onTap;

  const _ActionRow({required this.icon, required this.label, this.color, this.busy = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final fg = color == null ? c.ink : c.onPastel;
    return BrutalCard(
      margin: const EdgeInsets.only(bottom: 6),
      color: color,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      child: Row(
        children: [
          Icon(icon, size: 22, color: fg),
          const SizedBox(width: 14),
          Expanded(child: Text(label, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: fg))),
          busy
              ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5, color: fg))
              : Icon(Icons.arrow_forward_rounded, size: 20, color: fg),
        ],
      ),
    );
  }
}

class _SmallButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;

  const _SmallButton({required this.label, required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    return BrutalCard(
      shadow: 3,
      borderRadius: Brutal.radiusPill,
      color: c.butter,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: c.onPastel),
          const SizedBox(width: 5),
          Text(label, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: c.onPastel)),
        ],
      ),
    );
  }
}
