import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:stride/core/widgets/primary_button.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';
import 'package:stride/features/auth/providers/auth_provider.dart';
import 'package:stride/features/tracking/presentation/tracking_screen.dart';
import 'package:stride/features/onboarding/presentation/onboarding_screen.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';
import 'package:stride/l10n/l10n.dart';

class SyncPromptScreen extends ConsumerStatefulWidget {
  /// True when we couldn't tell whether the account has cloud data. The user
  /// is offered a retry instead of being sent to onboarding as if new.
  final bool cloudUnreachable;

  const SyncPromptScreen({super.key, this.cloudUnreachable = false});

  /// Where a signed-in user with no local profile should go next.
  static Future<Widget> routeFor(WidgetRef ref, String uid) async {
    switch (await ref.read(syncEngineProvider).checkCloudData(uid)) {
      case CloudDataStatus.exists:
        return const SyncPromptScreen();
      case CloudDataStatus.unknown:
        return const SyncPromptScreen(cloudUnreachable: true);
      case CloudDataStatus.empty:
        return const OnboardingScreen();
    }
  }

  @override
  ConsumerState<SyncPromptScreen> createState() => _SyncPromptScreenState();
}

class _SyncPromptScreenState extends ConsumerState<SyncPromptScreen> {
  bool _isSyncing = false;
  bool _isWiping = false;

  Future<void> _handleSyncNow() async {
    final user = ref.read(authProvider);
    if (user == null) return;
    setState(() => _isSyncing = true);

    final Widget next;
    try {
      if (widget.cloudUnreachable) {
        // Retry the check; it decides between this prompt and onboarding.
        next = await SyncPromptScreen.routeFor(ref, user.uid);
        if (next is SyncPromptScreen && next.cloudUnreachable) {
          throw SyncException(SyncError.unreachable);
        }
      } else {
        await ref.read(syncEngineProvider).pullFromCloud(user.uid);
        // Runs but no saved profile (older accounts): ask for real details
        // rather than inventing them, since calories depend on weight.
        next = await LocalDatabase.instance.getUserProfile() != null
            ? const TrackingScreen()
            : const OnboardingScreen();
      }
    } catch (e) {
      debugPrint('Sync failed: $e');
      if (!mounted) return;
      setState(() => _isSyncing = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e is SyncException ? syncErrorText(context.l10n, e.error) : context.l10n.syncPromptSyncFailed),
        behavior: SnackBarBehavior.floating,
      ));
      return;
    }

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => next),
    );
  }

  /// Offline fallback: set up locally now; cloud history merges in on the
  /// next successful sync instead of being lost.
  void _handleContinueOffline() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const OnboardingScreen()),
    );
  }

  Future<void> _handleStartFresh() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.syncPromptStartFreshTitle),
        content: Text(ctx.l10n.syncPromptStartFreshBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.l10n.commonCancel)),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.l10n.syncPromptDeleteEverything, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _isWiping = true);
    final user = ref.read(authProvider);
    if (user != null) {
      try {
        await ref.read(syncEngineProvider).wipeCloudData(user.uid);
      } on SyncException catch (e) {
        if (!mounted) return;
        setState(() => _isWiping = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(syncErrorText(context.l10n, e.error)),
          behavior: SnackBarBehavior.floating,
        ));
        return;
      }
    }

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const OnboardingScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final unreachable = widget.cloudUnreachable;
    final l10n = context.l10n;
    return Scaffold(
      body: NotebookBackground(
        seed: 3,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 16, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Spacer(),
                BrutalCard(
                  color: unreachable ? c.blush : c.sky,
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 22),
                  child: Column(
                    children: [
                      Moop(size: 120, mood: unreachable ? MoopMood.shocked : MoopMood.excited),
                      const SizedBox(height: 16),
                      Text(
                        unreachable ? l10n.syncPromptUnreachableTitle : l10n.syncPromptWelcomeTitle,
                        style: text.headlineLarge?.copyWith(color: c.onPastel),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        unreachable
                            ? l10n.syncPromptUnreachableBody
                            : l10n.syncPromptWelcomeBody,
                        style: text.bodyLarge?.copyWith(color: c.onPastel),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ).animate().fadeIn(duration: 350.ms).slideY(begin: 0.08, curve: Curves.easeOut),
                const Spacer(),
                PrimaryButton(
                  text: unreachable ? l10n.commonTryAgain : l10n.syncPromptSyncMyRuns,
                  icon: unreachable ? Icons.refresh_rounded : Icons.cloud_download_rounded,
                  isLoading: _isSyncing,
                  onPressed: (_isSyncing || _isWiping) ? () {} : _handleSyncNow,
                ),
                const SizedBox(height: 10),
                if (unreachable)
                  PrimaryButton(
                    text: l10n.syncPromptContinueWithoutSync,
                    color: c.surface,
                    foregroundColor: c.ink,
                    onPressed: _isSyncing ? () {} : _handleContinueOffline,
                  )
                else
                  PrimaryButton(
                    text: l10n.syncPromptStartFresh,
                    icon: Icons.delete_outline_rounded,
                    color: c.surface,
                    foregroundColor: c.coral,
                    isLoading: _isWiping,
                    onPressed: (_isSyncing || _isWiping) ? () {} : _handleStartFresh,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// User-facing wording for a [SyncError].
String syncErrorText(AppLocalizations l10n, SyncError error) => switch (error) {
      SyncError.unreachable => l10n.syncErrorUnreachable,
      SyncError.wipeFailed => l10n.syncErrorWipeFailed,
    };
