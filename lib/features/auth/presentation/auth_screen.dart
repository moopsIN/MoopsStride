import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:stride/theme/brutal_card.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:stride/core/widgets/primary_button.dart';
import 'package:stride/features/onboarding/presentation/onboarding_screen.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/tracking/presentation/tracking_screen.dart';
import 'package:stride/features/sync/presentation/sync_prompt_screen.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/features/auth/providers/auth_provider.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:stride/l10n/l10n.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;

  /// Friendly, translated text for an auth failure. Raw exception messages
  /// (Firebase, platform, Google sign-in) are English-only and technical, so
  /// anything not mapped here gets a generic message instead.
  String _getErrorMessage(Object e) {
    final l10n = context.l10n;
    if (e is FirebaseAuthException) {
      debugPrint('Auth failed: ${e.code} ${e.message}');
      return switch (e.code) {
        'invalid-email' => l10n.authErrorInvalidEmail,
        'weak-password' => l10n.authErrorWeakPassword,
        'email-already-in-use' => l10n.authErrorEmailInUse,
        'too-many-requests' => l10n.authErrorTooManyRequests,
        'network-request-failed' => l10n.authErrorNetwork,
        'user-disabled' => l10n.authErrorUserDisabled,
        'account-exists-with-different-credential' => l10n.authErrorDifferentCredential,
        _ => l10n.authErrorGeneric,
      };
    }
    debugPrint('Auth failed: $e');
    if (e is PlatformException) return l10n.authErrorPlatform;
    return l10n.authErrorGeneric;
  }

  void _handleGuestLogin() {
    _routeAfterLogin();
  }

  Future<void> _routeAfterLogin() async {
    final db = await LocalDatabase.instance.database;
    final profiles = await db.query('user_profile');
    
    if (profiles.isNotEmpty) {
      if (!mounted) return;
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      } else {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const TrackingScreen()),
        );
      }
    } else {
      final user = ref.read(authProvider);
      final next = user == null
          ? const OnboardingScreen()
          : await SyncPromptScreen.routeFor(ref, user.uid);

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => next),
      );
    }
  }

  Future<void> _handleEmailAuth(StateSetter setSheetState) async {
    final email = _emailController.text.trim();
    // Not trimmed: spaces are legitimate password characters.
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) return;

    setSheetState(() => _isLoading = true);
    
    try {
      await ref.read(authProvider.notifier).signInWithEmail(email, password);
      
      if (mounted) {
        if (Navigator.of(context).canPop()) Navigator.of(context).pop(); // Close sheet
        await _routeAfterLogin();
      }
    } on FirebaseAuthException catch (e) {
      if (e.code == 'invalid-credential' || e.code == 'user-not-found' || e.code == 'wrong-password') {
        if (mounted) {
          setSheetState(() => _isLoading = false);
          _showSignInFailedDialog(email, password, setSheetState);
        }
        return;
      }
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_getErrorMessage(e)),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_getErrorMessage(e)),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } finally {
      if (mounted) {
        setSheetState(() => _isLoading = false);
      }
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
    ));
  }

  /// Firebase reports a wrong password and an unknown email the same way
  /// (enumeration protection), so offer both paths instead of guessing.
  void _showSignInFailedDialog(String email, String password, StateSetter setSheetState) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.authSignInFailedTitle),
        content: Text(ctx.l10n.authSignInFailedBody(email)),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _sendPasswordReset(email);
            },
            child: Text(ctx.l10n.authForgotPassword),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.l10n.commonTryAgain),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _showCreateAccountDialog(email, password, setSheetState);
            },
            child: Text(ctx.l10n.authCreateAccount),
          ),
        ],
      ),
    );
  }

  /// Asks for the password again so a typo can't silently become the
  /// account's password.
  void _showCreateAccountDialog(String email, String password, StateSetter setSheetState) {
    final confirmController = TextEditingController();
    String? error;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(ctx.l10n.authCreateAccount),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(ctx.l10n.authConfirmPasswordFor(email)),
              const SizedBox(height: 16),
              TextField(
                controller: confirmController,
                obscureText: true,
                autofocus: true,
                decoration: InputDecoration(labelText: ctx.l10n.authConfirmPasswordLabel, errorText: error),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(ctx.l10n.commonCancel)),
            FilledButton(
              onPressed: () {
                if (confirmController.text != password) {
                  setDialogState(() => error = ctx.l10n.authPasswordsDontMatch);
                  return;
                }
                Navigator.of(ctx).pop();
                _createAccount(email, password, setSheetState);
              },
              child: Text(ctx.l10n.authCreate),
            ),
          ],
        ),
      ),
    ).whenComplete(confirmController.dispose);
  }

  Future<void> _createAccount(String email, String password, StateSetter setSheetState) async {
    setSheetState(() => _isLoading = true);
    try {
      await ref.read(authProvider.notifier).signUpWithEmail(email, password);
      if (mounted) {
        if (Navigator.of(context).canPop()) Navigator.of(context).pop(); // close sheet
        _showSnack(context.l10n.authAccountCreated);
        await _routeAfterLogin();
      }
    } catch (err) {
      if (mounted) _showSnack(_getErrorMessage(err));
    } finally {
      if (mounted) setSheetState(() => _isLoading = false);
    }
  }

  Future<void> _sendPasswordReset(String email) async {
    if (email.isEmpty) {
      _showSnack(context.l10n.authEnterEmailFirst);
      return;
    }
    try {
      await ref.read(authProvider.notifier).sendPasswordReset(email);
      // Same message whether or not the account exists, to avoid leaking it.
      if (mounted) _showSnack(context.l10n.authResetLinkSent(email));
    } catch (e) {
      if (mounted) _showSnack(_getErrorMessage(e));
    }
  }

  Future<void> _handleGoogleLogin() async {
    setState(() => _isLoading = true);
    try {
      final signedIn = await ref.read(authProvider.notifier).signInWithGoogle();
      if (signedIn && mounted) {
        await _routeAfterLogin();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_getErrorMessage(e)),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _showEmailAuthSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            final text = Theme.of(context).textTheme;
            final l10n = context.l10n;
            return Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 44,
                          height: 5,
                          decoration: BoxDecoration(
                            color: context.stride.outline,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(l10n.authEmailSheetTitle, style: text.headlineLarge),
                      const SizedBox(height: 4),
                      Text(l10n.authEmailSheetSubtitle, style: text.bodyMedium),
                      const SizedBox(height: 20),
                      TextField(
                        controller: _emailController,
                        decoration: InputDecoration(
                          labelText: l10n.authEmailLabel,
                          prefixIcon: const Icon(Icons.alternate_email_rounded),
                        ),
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.email],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _passwordController,
                        decoration: InputDecoration(
                          labelText: l10n.authPasswordLabel,
                          prefixIcon: const Icon(Icons.lock_outline_rounded),
                        ),
                        obscureText: true,
                        autofillHints: const [AutofillHints.password],
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () => _sendPasswordReset(_emailController.text.trim()),
                          child: Text(l10n.authForgotPassword),
                        ),
                      ),
                      const SizedBox(height: 4),
                      PrimaryButton(
                        text: l10n.commonContinue,
                        isLoading: _isLoading,
                        onPressed: () => _handleEmailAuth(setSheetState),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    return Scaffold(
      body: NotebookBackground(
        seed: 1,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 16, 20),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight - 36),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Hero block: Moop on butter, wordmark, promise.
                    BrutalCard(
                      color: c.butter,
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('stride',
                                        style: text.displayLarge?.copyWith(fontSize: 60, color: c.onPastel, letterSpacing: -2)),
                                    const SizedBox(height: 6),
                                    BrutalPill(text: 'BY MOOPS', color: c.blush),
                                  ],
                                ),
                              ),
                              const Moop(size: 104, mood: MoopMood.happy, greet: true, idleWave: Duration(seconds: 9)),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Text(
                            l10n.authTagline,
                            style: text.bodyLarge?.copyWith(color: c.onPastel, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ),
                    ).animate().fadeIn(duration: 400.ms).slideY(begin: 0.08, curve: Curves.easeOut),
                    const SizedBox(height: 28),
                    PrimaryButton(
                      text: l10n.authStartTracking,
                      icon: Icons.directions_run_rounded,
                      isLoading: _isLoading,
                      onPressed: _handleGuestLogin,
                    ),
                    const SizedBox(height: 22),
                    Row(
                      children: [
                        Expanded(child: Divider(color: c.outline.withValues(alpha: 0.25), thickness: 2)),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(l10n.authBackUpDivider, style: text.labelSmall),
                        ),
                        Expanded(child: Divider(color: c.outline.withValues(alpha: 0.25), thickness: 2)),
                      ],
                    ),
                    const SizedBox(height: 18),
                    PrimaryButton(
                      text: l10n.authContinueWithGoogle,
                      icon: Icons.g_mobiledata_rounded,
                      color: c.surface,
                      foregroundColor: c.ink,
                      onPressed: _isLoading ? () {} : _handleGoogleLogin,
                    ),
                    const SizedBox(height: 10),
                    PrimaryButton(
                      text: l10n.authContinueWithEmail,
                      icon: Icons.alternate_email_rounded,
                      color: c.sky,
                      onPressed: _isLoading ? () {} : _showEmailAuthSheet,
                    ),
                    const SizedBox(height: 24),
                    Text(
                      l10n.authLocalOnlyNote,
                      textAlign: TextAlign.center,
                      style: text.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
