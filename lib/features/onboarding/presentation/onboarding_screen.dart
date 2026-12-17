import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:stride/core/widgets/moop.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:stride/core/widgets/primary_button.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/features/onboarding/providers/onboarding_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/theme/brutal_card.dart';
import 'package:stride/features/tracking/presentation/tracking_screen.dart';
import 'package:stride/features/tracking/providers/native_location_service.dart';
import 'package:stride/features/profile/profile_labels.dart';
import 'package:stride/l10n/l10n.dart';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final PageController _pageController = PageController();
  int _currentPage = 0;

  final _heightController = TextEditingController(text: '170');
  final _weightController = TextEditingController(text: '70');
  final _ageController = TextEditingController(text: '25');

  static const _stepCount = 8;

  // Moop reacts to what the user does on each step.
  MoopReaction _moopReaction = MoopReaction.wave;
  int _moopTick = 0;
  bool _typing = false;

  // Permission steps (6-8): foreground location, activity and notifications,
  // each with its own explanation. Background location ("allow all the
  // time") is never requested: runs start from the app, and the location
  // foreground service keeps tracking with the screen off on while-in-use.
  bool _locationGranted = false;
  bool _activityGranted = false;
  bool _notificationGranted = false;
  bool _locationRequesting = false;
  bool _activityRequesting = false;
  bool _notificationRequesting = false;

  @override
  void initState() {
    super.initState();
    _refreshPermissionStatuses();
  }

  /// So the steps show "already allowed" instead of an Allow button if the
  /// user granted these earlier (e.g. they backed out of onboarding once).
  Future<void> _refreshPermissionStatuses() async {
    final location = await Permission.locationWhenInUse.status;
    final activity = Platform.isAndroid ? await Permission.activityRecognition.status : PermissionStatus.granted;
    final notification = Platform.isAndroid ? await Permission.notification.status : PermissionStatus.granted;
    if (!mounted) return;
    setState(() {
      _locationGranted = location.isGranted;
      _activityGranted = activity.isGranted;
      _notificationGranted = notification.isGranted;
    });
  }

  Future<void> _requestLocationPermission() async {
    setState(() => _locationRequesting = true);
    final granted = await ref.read(locationServiceProvider).requestPermission();
    if (!mounted) return;
    setState(() {
      _locationGranted = granted;
      _locationRequesting = false;
    });
    _react(granted ? MoopReaction.cheer : MoopReaction.nod);
  }

  Future<void> _requestActivityPermission() async {
    if (!Platform.isAndroid) {
      setState(() => _activityGranted = true);
      return;
    }
    setState(() => _activityRequesting = true);
    final status = await Permission.activityRecognition.request();
    if (!mounted) return;
    setState(() {
      _activityGranted = status.isGranted;
      _activityRequesting = false;
    });
    _react(status.isGranted ? MoopReaction.cheer : MoopReaction.nod);
  }

  Future<void> _requestNotificationPermission() async {
    if (!Platform.isAndroid) {
      setState(() => _notificationGranted = true);
      return;
    }
    setState(() => _notificationRequesting = true);
    final status = await Permission.notification.request();
    if (!mounted) return;
    setState(() {
      _notificationGranted = status.isGranted;
      _notificationRequesting = false;
    });
    _react(status.isGranted ? MoopReaction.cheer : MoopReaction.nod);
  }

  void _react(MoopReaction reaction) => setState(() {
        _moopReaction = reaction;
        _moopTick++;
      });

  /// Waves hello on each step and now and then after; cheers at choices,
  /// hops on Next, and watches (and nods along to) whatever is being typed.
  Widget _moop(int step) => Moop(
        size: 64,
        mood: step == _stepCount ? MoopMood.excited : MoopMood.idle,
        greet: true,
        idleWave: const Duration(seconds: 7),
        reaction: _moopReaction,
        reactionTick: _moopTick,
        look: _typing ? const Offset(-5, 6) : Offset.zero,
      );

  @override
  void dispose() {
    _pageController.dispose();
    _heightController.dispose();
    _weightController.dispose();
    _ageController.dispose();
    super.dispose();
  }

  void _nextPage() {
    _react(MoopReaction.hop);
    FocusScope.of(context).unfocus();
    if (_currentPage < _stepCount - 1) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
      );
    } else {
      _finishOnboarding();
    }
  }

  void _previousPage() {
    FocusScope.of(context).unfocus();
    if (_currentPage > 0) {
      _pageController.previousPage(
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
      );
    }
  }

  void _finishOnboarding() async {
    final height = parseUserDouble(_heightController.text) ?? 170.0;
    var weight = parseUserDouble(_weightController.text) ?? 70.0;
    final isKg = ref.read(isKgProvider);
    if (!isKg) {
      weight = lbsToKg(weight);
    }
    
    final age = int.tryParse(_ageController.text) ?? 25;

    ref.read(onboardingProvider.notifier).setHeightWeight(height, weight);
    
    // We update the gender in state on tap, but age from the controller
    final gender = ref.read(onboardingProvider).gender;
    ref.read(onboardingProvider.notifier).setGenderAge(
      gender.isEmpty ? 'Not specified' : gender, 
      age
    );

    final success = await ref.read(onboardingProvider.notifier).saveProfile();

    if (success && mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const TrackingScreen()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(onboardingProvider);

    return Scaffold(
      body: NotebookBackground(
        seed: 2,
        child: SafeArea(
          child: Column(
            children: [
              // Header: back button + progress
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 52,
                      height: 48,
                      child: _currentPage > 0
                          ? BrutalCard(
                              width: 44,
                              height: 44,
                              borderRadius: 22,
                              shadow: 3,
                              color: context.stride.surface,
                              onTap: _previousPage,
                              child: Icon(Icons.arrow_back_rounded, size: 22, color: context.stride.ink),
                            )
                          : null,
                    ),
                    Expanded(
                      child: Row(
                        children: List.generate(_stepCount, (index) {
                          final c = context.stride;
                          final reached = index <= _currentPage;
                          return Expanded(
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 300),
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              height: 12,
                              decoration: BoxDecoration(
                                color: reached ? c.go : c.surface,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: c.outline, width: 2),
                              ),
                            ),
                          );
                        }),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
  
              Expanded(
                child: PageView(
                  controller: _pageController,
                  physics: const NeverScrollableScrollPhysics(), // Disable swipe to force button clicks
                  onPageChanged: (idx) => setState(() => _currentPage = idx),
                  children: [
                    _buildGoalStep(),
                    _buildExperienceStep(),
                    _buildGenderAgeStep(),
                    _buildHeightWeightStep(),
                    _buildActivityStep(),
                    _buildLocationPermissionStep(),
                    _buildStepsPermissionStep(),
                    _buildNotificationPermissionStep(),
                  ],
                ),
              ),
  
              // Footer Navigation
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 16, 16),
                child: PrimaryButton(
                  text: _currentPage == _stepCount - 1 ? context.l10n.onboardingGetStarted : context.l10n.commonNext,
                  isLoading: state.isSaving,
                  onPressed: _nextPage,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGoalStep() {
    final l10n = context.l10n;
    return _StepContainer(
      step: 1,
      total: _stepCount,
      moop: _moop(1),
      title: l10n.onboardingGoalTitle,
      children: [
        _buildOptionChip(l10n.onboardingGoalEndurance, () {
          ref.read(onboardingProvider.notifier).setGoal('Endurance');
        }, ref.read(onboardingProvider).goal == 'Endurance'),
        _buildOptionChip(l10n.onboardingGoalWeightLoss, () {
          ref.read(onboardingProvider.notifier).setGoal('Weight Loss');
        }, ref.read(onboardingProvider).goal == 'Weight Loss'),
        _buildOptionChip(l10n.onboardingGoalFun, () {
          ref.read(onboardingProvider.notifier).setGoal('Fun');
        }, ref.read(onboardingProvider).goal == 'Fun'),
      ],
    );
  }

  Widget _buildExperienceStep() {
    final l10n = context.l10n;
    return _StepContainer(
      step: 2,
      total: _stepCount,
      moop: _moop(2),
      title: l10n.onboardingExperienceTitle,
      children: [
        _buildOptionChip(profileValueLabel(l10n, 'Beginner'), () {
          ref.read(onboardingProvider.notifier).setExperienceLevel('Beginner');
        }, ref.read(onboardingProvider).experienceLevel == 'Beginner'),
        _buildOptionChip(profileValueLabel(l10n, 'Intermediate'), () {
          ref.read(onboardingProvider.notifier).setExperienceLevel('Intermediate');
        }, ref.read(onboardingProvider).experienceLevel == 'Intermediate'),
        _buildOptionChip(profileValueLabel(l10n, 'Advanced'), () {
          ref.read(onboardingProvider.notifier).setExperienceLevel('Advanced');
        }, ref.read(onboardingProvider).experienceLevel == 'Advanced'),
      ],
    );
  }

  Widget _buildGenderAgeStep() {
    final l10n = context.l10n;
    return _StepContainer(
      step: 3,
      total: _stepCount,
      moop: _moop(3),
      title: l10n.onboardingGenderAgeTitle,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _buildGenderIconChip('Male', Icons.male),
            _buildGenderIconChip('Female', Icons.female),
            _buildGenderIconChip('Other', Icons.transgender),
          ],
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(child: _buildMetricField(_ageController, l10n.onboardingAge, l10n.onboardingYearsUnit, isInt: true)),
          ],
        ),
      ],
    );
  }

  Widget _buildGenderIconChip(String label, IconData icon) {
    final c = context.stride;
    final isSelected = ref.read(onboardingProvider).gender == label;
    return BrutalCard(
      width: 92,
      height: 100,
      color: isSelected ? c.butter : c.surface,
      onTap: () {
        _react(MoopReaction.cheer);
        ref.read(onboardingProvider.notifier).setGenderAge(label, int.tryParse(_ageController.text) ?? 25);
      },
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 34, color: isSelected ? c.onPastel : c.ink),
          const SizedBox(height: 6),
          Text(profileValueLabel(context.l10n, label).toUpperCase(),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(color: isSelected ? c.onPastel : c.ink)),
        ],
      ),
    );
  }

  Widget _buildHeightWeightStep() {
    final isKm = ref.watch(isKmProvider);
    final isKg = ref.watch(isKgProvider);
    final theme = Theme.of(context);
    final l10n = context.l10n;

    return _StepContainer(
      step: 4,
      total: _stepCount,
      moop: _moop(4),
      title: l10n.onboardingAboutYouTitle,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Column(
              children: [
                Text(l10n.onboardingDistanceUnits, style: theme.textTheme.labelSmall),
                const SizedBox(height: 8),
                Transform.scale(
                  scale: 1.1,
                  child: SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('km')),
                      ButtonSegment(value: false, label: Text('mi')),
                    ],
                    selected: {isKm},
                    onSelectionChanged: (set) => ref.read(isKmProvider.notifier).setKm(set.first),
                    showSelectedIcon: false,
                  ),
                ),
              ],
            ),
            Column(
              children: [
                Text(l10n.onboardingWeightUnits, style: theme.textTheme.labelSmall),
                const SizedBox(height: 8),
                Transform.scale(
                  scale: 1.1,
                  child: SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('kg')),
                      ButtonSegment(value: false, label: Text('lbs')),
                    ],
                    selected: {isKg},
                    onSelectionChanged: (set) => ref.read(isKgProvider.notifier).setKg(set.first),
                    showSelectedIcon: false,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        Divider(color: theme.colorScheme.onSurface.withValues(alpha: 0.1)),
        const SizedBox(height: 16),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _heightController,
          builder: (context, value, child) {
            final cm = parseUserDouble(value.text) ?? 0.0;
            return Row(
              children: [
                Expanded(
                  flex: 6,
                  child: _buildMetricField(_heightController, l10n.onboardingHeight, 'cm'),
                ),
                Expanded(
                  flex: 4,
                  child: Center(
                    child: Text(
                      formatHeightToFtIn(cm),
                      style: theme.textTheme.headlineSmall?.copyWith(color: context.stride.inkMuted),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _weightController,
          builder: (context, value, child) {
            final weight = parseUserDouble(value.text) ?? 0.0;
            final conversionText = isKg 
                ? '${context.fixed(kgToLbs(weight), 1)} lbs'
                : '${context.fixed(lbsToKg(weight), 1)} kg';
            
            return Row(
              children: [
                Expanded(
                  flex: 6,
                  child: _buildMetricField(_weightController, l10n.onboardingWeight, isKg ? 'kg' : 'lbs'),
                ),
                Expanded(
                  flex: 4,
                  child: Center(
                    child: Text(
                      weight > 0 ? conversionText : '--',
                      style: theme.textTheme.headlineSmall?.copyWith(color: context.stride.inkMuted),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 24),
        AnimatedBuilder(
          animation: Listenable.merge([_heightController, _weightController]),
          builder: (context, _) {
            final heightCm = parseUserDouble(_heightController.text) ?? 0.0;
            var weight = parseUserDouble(_weightController.text) ?? 0.0;
            
            if (!isKg) {
              weight = lbsToKg(weight);
            }
            
            double bmi = 0.0;
            if (heightCm > 0 && weight > 0) {
              final heightM = heightCm / 100.0;
              bmi = weight / (heightM * heightM);
            }
            
            final c = context.stride;
            String category = '';
            Color color = c.surface;
            if (bmi > 0) {
              if (bmi < 18.5) {
                category = l10n.onboardingBmiUnderweight;
                color = c.sky;
              } else if (bmi < 25) {
                category = l10n.onboardingBmiNormal;
                color = c.sage;
              } else if (bmi < 30) {
                category = l10n.onboardingBmiOverweight;
                color = c.butter;
              } else {
                category = l10n.onboardingBmiObese;
                color = c.blush;
              }
            }

            return bmi > 0 ? BrutalCard(
              color: color,
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.onboardingBmiLabel, style: theme.textTheme.labelSmall?.copyWith(color: c.onPastel)),
                      const SizedBox(height: 4),
                      Text(context.fixed(bmi, 1), style: theme.textTheme.displaySmall?.copyWith(color: c.onPastel)),
                    ],
                  ),
                  BrutalPill(text: category.toUpperCase(), color: c.surface),
                ],
              ),
            ).animate().fadeIn() : const SizedBox.shrink();
          },
        ),
      ],
    );
  }

  Widget _buildMetricField(TextEditingController controller, String label, String unit, {bool isInt = false}) {
    final theme = Theme.of(context);
    return BrutalCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        children: [
          Text(label.toUpperCase(), style: theme.textTheme.labelSmall),
          Focus(
            // Moop looks at the field being typed in and nods per keystroke.
            onFocusChange: (focused) => setState(() => _typing = focused),
            child: TextField(
              controller: controller,
              onChanged: (_) => _react(MoopReaction.nod),
              keyboardType: TextInputType.numberWithOptions(decimal: !isInt),
              textAlign: TextAlign.center,
              style: theme.textTheme.displayLarge?.copyWith(fontSize: 26),
              decoration: InputDecoration(
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                suffixText: unit,
                suffixStyle: theme.textTheme.bodyMedium,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActivityStep() {
    final l10n = context.l10n;
    return _StepContainer(
      step: 5,
      total: _stepCount,
      moop: _moop(5),
      title: l10n.onboardingActivityTitle,
      children: [
        _buildOptionChip(profileValueLabel(l10n, 'Sedentary'), () {
          ref.read(onboardingProvider.notifier).setActivityLevel('Sedentary');
        }, ref.read(onboardingProvider).activityLevel == 'Sedentary'),
        _buildOptionChip(profileValueLabel(l10n, 'Light'), () {
          ref.read(onboardingProvider.notifier).setActivityLevel('Light');
        }, ref.read(onboardingProvider).activityLevel == 'Light'),
        _buildOptionChip(profileValueLabel(l10n, 'Active'), () {
          ref.read(onboardingProvider.notifier).setActivityLevel('Active');
        }, ref.read(onboardingProvider).activityLevel == 'Active'),
      ],
    );
  }

  Widget _buildLocationPermissionStep() {
    final l10n = context.l10n;
    return _StepContainer(
      step: 6,
      total: _stepCount,
      moop: _moop(6),
      title: l10n.onboardingLocationTitle,
      children: [
        _PermissionCard(
          icon: Icons.location_on_rounded,
          color: context.stride.sky,
          description: l10n.onboardingLocationDescription,
          granted: _locationGranted,
          requesting: _locationRequesting,
          grantedLabel: l10n.onboardingLocationGranted,
          actionLabel: l10n.onboardingLocationAction,
          onTap: _requestLocationPermission,
        ),
      ],
    );
  }

  Widget _buildStepsPermissionStep() {
    final l10n = context.l10n;
    return _StepContainer(
      step: 7,
      total: _stepCount,
      moop: _moop(7),
      title: l10n.onboardingStepsTitle,
      children: [
        _PermissionCard(
          icon: Icons.directions_walk_rounded,
          color: context.stride.sage,
          description: l10n.onboardingStepsDescription,
          granted: _activityGranted,
          requesting: _activityRequesting,
          grantedLabel: l10n.onboardingStepsGranted,
          actionLabel: l10n.onboardingStepsAction,
          onTap: _requestActivityPermission,
        ),
      ],
    );
  }

  Widget _buildNotificationPermissionStep() {
    final l10n = context.l10n;
    return _StepContainer(
      step: 8,
      total: _stepCount,
      moop: _moop(8),
      title: l10n.onboardingNotificationsTitle,
      children: [
        _PermissionCard(
          icon: Icons.notifications_active_rounded,
          color: context.stride.blush,
          description: l10n.onboardingNotificationsDescription,
          granted: _notificationGranted,
          requesting: _notificationRequesting,
          grantedLabel: l10n.onboardingNotificationsGranted,
          actionLabel: l10n.onboardingNotificationsAction,
          onTap: _requestNotificationPermission,
        ),
      ],
    );
  }

  Widget _buildOptionChip(String label, VoidCallback onTap, bool isSelected) {
    final c = context.stride;
    // A selected option pops (scale overshoot) and its check spins in.
    return TweenAnimationBuilder<double>(
      key: ValueKey('$label-$isSelected'),
      tween: Tween(begin: isSelected ? 0.94 : 1.0, end: 1.0),
      duration: const Duration(milliseconds: 450),
      curve: const ElasticOutCurve(0.6),
      builder: (context, scale, child) => Transform.scale(scale: scale, child: child),
      child: BrutalCard(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
        color: isSelected ? c.butter : c.surface,
        onTap: () {
          onTap();
          _react(MoopReaction.cheer); // also rebuilds: options read the provider directly
        },
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(color: isSelected ? c.onPastel : c.ink),
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              transitionBuilder: (child, anim) => RotationTransition(
                turns: Tween(begin: -0.25, end: 0.0).animate(anim),
                child: ScaleTransition(scale: anim, child: child),
              ),
              child: Icon(
                isSelected ? Icons.check_circle_rounded : Icons.circle_outlined,
                key: ValueKey(isSelected),
                color: isSelected ? c.onPastel : c.ink.withValues(alpha: 0.35),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StepContainer extends StatelessWidget {
  final int step;
  final int total;
  final String title;
  final Widget moop;
  final List<Widget> children;

  const _StepContainer({
    required this.step,
    required this.total,
    required this.title,
    required this.moop,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 20),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    BrutalPill(text: context.l10n.onboardingStepOf(step, total), color: context.stride.sky),
                    const SizedBox(height: 12),
                    Text(title, style: theme.textTheme.headlineLarge),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              moop,
            ],
          ).animate().fadeIn(duration: 350.ms),
          const SizedBox(height: 28),
          ...children.animate(interval: 100.ms).fadeIn(duration: 400.ms).slideX(begin: 0.1, end: 0),
        ],
      ),
    );
  }
}

/// One permission, explained, with its own Allow action. Always skippable —
/// the bottom Next button works regardless, so declining never blocks
/// onboarding; the feature that needs the permission just asks again later.
class _PermissionCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String description;
  final bool granted;
  final bool requesting;
  final String grantedLabel;
  final String actionLabel;
  final VoidCallback onTap;

  const _PermissionCard({
    required this.icon,
    required this.color,
    required this.description,
    required this.granted,
    required this.requesting,
    required this.grantedLabel,
    required this.actionLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    return BrutalCard(
      color: color,
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: c.surface,
              shape: BoxShape.circle,
              border: Border.all(color: c.outline, width: Brutal.outline),
            ),
            child: Icon(icon, size: 28, color: c.ink),
          ),
          const SizedBox(height: 16),
          Text(description, style: text.bodyLarge?.copyWith(color: c.onPastel, height: 1.4)),
          const SizedBox(height: 20),
          PrimaryButton(
            text: granted ? grantedLabel : actionLabel,
            icon: granted ? Icons.check_circle_rounded : null,
            isLoading: requesting,
            color: granted ? c.surface : c.ink,
            foregroundColor: granted ? c.ink : c.background,
            onPressed: granted ? () {} : onTap,
          ),
          const SizedBox(height: 10),
          Text(
            granted ? context.l10n.onboardingPermissionGrantedHint : context.l10n.onboardingPermissionSkipHint,
            textAlign: TextAlign.center,
            style: text.labelSmall?.copyWith(color: c.onPastel),
          ),
        ],
      ),
    );
  }
}
