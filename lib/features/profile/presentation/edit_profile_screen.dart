import 'package:flutter/material.dart';
import 'package:stride/theme/notebook_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:stride/core/widgets/primary_button.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';
import 'package:stride/core/widgets/screen_header.dart';
import 'package:stride/features/profile/profile_labels.dart';
import 'package:stride/l10n/l10n.dart';

class EditProfileScreen extends ConsumerStatefulWidget {
  const EditProfileScreen({super.key});

  @override
  ConsumerState<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends ConsumerState<EditProfileScreen> {
  final _formKey = GlobalKey<FormState>();

  final _heightController = TextEditingController();
  final _weightController = TextEditingController();
  final _ageController = TextEditingController();

  String? _selectedGoal;
  String? _selectedExperience;
  String? _selectedActivity;
  String? _selectedGender;

  final _goals = ['Endurance', 'Weight Loss', 'Fun'];
  final _experiences = ['Beginner', 'Intermediate', 'Advanced'];
  final _activities = ['Sedentary', 'Light', 'Active'];
  final _genders = ['Male', 'Female', 'Other', 'Not specified'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final state = ref.read(profileProvider).value;
      if (state != null) {
        setState(() {
          _heightController.text = state.height.toString();
          
          final isKg = ref.read(isKgProvider);
          final displayWeight = isKg ? state.weight : kgToLbs(state.weight);
          _weightController.text = displayWeight.toStringAsFixed(1);
          
          _ageController.text = state.age.toString();
          if (_goals.contains(state.goal)) _selectedGoal = state.goal;
          if (_experiences.contains(state.experienceLevel)) _selectedExperience = state.experienceLevel;
          if (_activities.contains(state.activityLevel)) _selectedActivity = state.activityLevel;
          if (_genders.contains(state.gender)) _selectedGender = state.gender;
        });
      }
    });
  }

  @override
  void dispose() {
    _heightController.dispose();
    _weightController.dispose();
    _ageController.dispose();
    super.dispose();
  }

  Future<void> _saveProfile() async {
    if (!_formKey.currentState!.validate()) return;

    final height = parseUserDouble(_heightController.text) ?? 170.0;
    var weight = parseUserDouble(_weightController.text) ?? 70.0;
    
    final isKg = ref.read(isKgProvider);
    if (!isKg) {
      weight = lbsToKg(weight);
    }
    
    final age = int.tryParse(_ageController.text) ?? 25;

    final success = await ref.read(profileProvider.notifier).updateProfile(
      goal: _selectedGoal ?? '',
      experienceLevel: _selectedExperience ?? '',
      gender: _selectedGender ?? '',
      age: age,
      height: height,
      weight: weight,
      activityLevel: _selectedActivity ?? '',
    );

    if (success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.editProfileUpdated)),
      );
      Navigator.of(context).pop();
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.editProfileUpdateFailed)),
      );
    }
  }

  Widget _sectionLabel(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 12),
      child: Text(
        text,
        style: theme.textTheme.labelSmall,
      ),
    );
  }

  Widget _buildDropdownItem(String? value, List<String> items, Function(String?) onChanged) {
    final theme = Theme.of(context);
    return BrutalCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          dropdownColor: theme.colorScheme.surface,
          icon: Icon(Icons.keyboard_arrow_down_rounded, color: context.stride.ink),
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.bold,
            color: theme.colorScheme.onSurface,
          ),
          items: items.map((String val) {
            return DropdownMenuItem<String>(
              value: val,
              child: Text(profileValueLabel(context.l10n, val)),
            );
          }).toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildMetricField(
      BuildContext context, String label, TextEditingController controller, String unit, {bool isInt = false, String? subtitle}) {
    final theme = Theme.of(context);
    return Expanded(
      child: BrutalCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          children: [
            Text(label, style: theme.textTheme.labelSmall),
            TextFormField(
              controller: controller,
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
            if (subtitle != null) ...[
              Text(
                subtitle,
                style: theme.textTheme.labelMedium?.copyWith(color: context.stride.inkMuted),
              ),
            ]
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(profileProvider);
    final isKg = ref.watch(isKgProvider);
    final l10n = context.l10n;

    return Scaffold(
      body: NotebookBackground(
        seed: 9,
        child: SafeArea(
          child: Column(
            children: [
              ScreenHeader(title: l10n.editProfileTitle),
              Expanded(
                child: state.when(
          data: (profileState) {
            return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 16, 32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionLabel(context, l10n.editProfileBodyMetrics),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _heightController,
                            builder: (context, value, child) {
                              final cm = parseUserDouble(value.text) ?? 0.0;
                              return _buildMetricField(context, l10n.editProfileHeight, _heightController, 'cm', subtitle: formatHeightToFtIn(cm));
                            },
                          ),
                          const SizedBox(width: 14),
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _weightController,
                            builder: (context, value, child) {
                              final weight = parseUserDouble(value.text) ?? 0.0;
                              final conversionText = isKg 
                                  ? '${context.fixed(kgToLbs(weight), 1)} lbs'
                                  : '${context.fixed(lbsToKg(weight), 1)} kg';
                              return _buildMetricField(
                                context, 
                                l10n.editProfileWeight,
                                _weightController, 
                                isKg ? 'kg' : 'lbs',
                                subtitle: weight > 0 ? conversionText : '--',
                              );
                            },
                          ),
                        ],
                      ).animate().fadeIn(duration: 350.ms).slideY(begin: 0.08),
  
                      const SizedBox(height: 24),
                      _sectionLabel(context, l10n.editProfilePersonalDetails),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildMetricField(context, l10n.editProfileAge, _ageController, l10n.editProfileYearsUnit, isInt: true),
                          const SizedBox(width: 14),
                          Expanded(
                            child: BrutalCard(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              child: Column(
                                children: [
                                  Text(l10n.editProfileGender, style: theme.textTheme.labelSmall),
                                  const SizedBox(height: 4),
                                  DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      value: _selectedGender,
                                      isExpanded: true,
                                      alignment: Alignment.center,
                                      dropdownColor: theme.colorScheme.surface,
                                      icon: Icon(Icons.keyboard_arrow_down_rounded, color: context.stride.ink),
                                      style: theme.textTheme.titleMedium?.copyWith(
                                        fontWeight: FontWeight.bold,
                                        color: theme.colorScheme.onSurface,
                                      ),
                                      items: _genders.map((String value) {
                                        return DropdownMenuItem<String>(
                                          value: value,
                                          child: Text(profileValueLabel(l10n, value)),
                                        );
                                      }).toList(),
                                      onChanged: (newValue) {
                                        setState(() {
                                          _selectedGender = newValue;
                                        });
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ).animate().fadeIn(duration: 350.ms, delay: 50.ms).slideY(begin: 0.08),
                      const SizedBox(height: 28),
  
                      _sectionLabel(context, l10n.editProfilePrimaryGoal),
                      _buildDropdownItem(
                        _selectedGoal,
                        _goals,
                        (val) => setState(() => _selectedGoal = val),
                      ),
                      const SizedBox(height: 18),
  
                      _sectionLabel(context, l10n.editProfileExperienceLevel),
                      _buildDropdownItem(
                        _selectedExperience,
                        _experiences,
                        (val) => setState(() => _selectedExperience = val),
                      ),
                      const SizedBox(height: 18),
  
                      _sectionLabel(context, l10n.editProfileActivityLevel),
                      _buildDropdownItem(
                        _selectedActivity,
                        _activities,
                        (val) => setState(() => _selectedActivity = val),
                      ),
  
                      const SizedBox(height: 36),
                      PrimaryButton(
                        text: l10n.editProfileSaveChanges,
                        isLoading: profileState.isSaving,
                        onPressed: _saveProfile,
                      ),
                    ],
                  ),
                ),
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, stack) => Center(
            child: Text(l10n.editProfileError('$err'), style: theme.textTheme.bodyMedium),
          ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
