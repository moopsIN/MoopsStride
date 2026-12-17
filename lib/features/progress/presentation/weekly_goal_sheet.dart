import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/providers/preferences_provider.dart';
import 'package:stride/core/utils/formatters.dart';
import 'package:stride/core/widgets/primary_button.dart';
import 'package:stride/features/profile/providers/profile_provider.dart';
import 'package:stride/features/progress/domain/weekly_goal.dart';
import 'package:stride/features/progress/providers/progress_provider.dart';
import 'package:stride/l10n/l10n.dart';
import 'package:stride/theme/app_theme.dart';
import 'package:stride/theme/brutal_card.dart';

/// Picks the weekly distance goal: presets in the user's unit, or custom.
Future<void> showWeeklyGoalSheet(BuildContext context) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => const WeeklyGoalSheet(),
    );

/// A goal value in the user's unit, without trailing zeros: "10", "6.2".
String goalValueText(BuildContext context, double meters, {required bool isKm}) {
  final value = WeeklyGoal.fromMeters(meters, isKm: isKm);
  final rounded = (value * 10).round() / 10;
  return rounded == rounded.roundToDouble() ? '${rounded.round()}' : context.fixed(rounded, 1);
}

class WeeklyGoalSheet extends ConsumerStatefulWidget {
  const WeeklyGoalSheet({super.key});

  @override
  ConsumerState<WeeklyGoalSheet> createState() => _WeeklyGoalSheetState();
}

class _WeeklyGoalSheetState extends ConsumerState<WeeklyGoalSheet> {
  /// A preset in the user's unit, or null for custom.
  int? _preset;
  bool _custom = false;
  final _customController = TextEditingController();
  bool _invalid = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final isKm = ref.read(isKmProvider);
    final goal = ref.read(profileProvider).value?.weeklyGoalMeters;
    if (goal == null) {
      _preset = 10;
    } else {
      _preset = WeeklyGoal.presetFor(goal, isKm: isKm);
      _custom = _preset == null;
      if (_custom) {
        // One decimal, without a trailing ".0". Either separator parses back.
        final value = (WeeklyGoal.fromMeters(goal, isKm: isKm) * 10).round() / 10;
        _customController.text = value == value.roundToDouble() ? '${value.round()}' : '$value';
      }
    }
  }

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final isKm = ref.read(isKmProvider);
    double value;
    if (_custom) {
      final typed = parseUserDouble(_customController.text);
      if (typed == null || typed < WeeklyGoal.minCustom || typed > WeeklyGoal.maxCustom) {
        setState(() => _invalid = true);
        return;
      }
      value = typed;
    } else {
      value = (_preset ?? 10).toDouble();
    }
    setState(() => _saving = true);
    await ref.read(profileProvider.notifier).setWeeklyGoal(WeeklyGoal.toMeters(value, isKm: isKm));
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _remove() async {
    setState(() => _saving = true);
    await ref.read(profileProvider.notifier).setWeeklyGoal(null);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.stride;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final isKm = ref.watch(isKmProvider);
    final unit = isKm ? 'km' : 'mi';
    final goal = ref.watch(profileProvider).value?.weeklyGoalMeters;
    final runs = ref.watch(progressProvider).activities;
    final now = DateTime.now();

    Widget chip(String label, {required bool selected, required VoidCallback onTap}) => BrutalCard(
          borderRadius: Brutal.radiusPill,
          shadow: selected ? 0 : 3,
          color: selected ? c.butter : c.surface,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          onTap: onTap,
          child: Text(label, style: text.titleMedium?.copyWith(color: selected ? c.onPastel : c.ink)),
        );

    return Padding(
      // Lift above the keyboard for the custom field.
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.goalSheetTitle, style: text.displaySmall),
              const SizedBox(height: 6),
              Text(l10n.goalSheetBody, style: text.bodyLarge?.copyWith(color: c.inkMuted)),
              if (goal != null) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.goalThisWeek(
                    goalValueText(context, goalProgress(runs, goal, now).doneMeters, isKm: isKm),
                    goalValueText(context, goal, isKm: isKm),
                    unit,
                  ),
                  style: text.titleSmall,
                ),
                if (goalStreak(runs, goal, now) case final streak when streak > 0)
                  Text(l10n.goalStreak(streak), style: text.bodyMedium?.copyWith(color: c.inkMuted)),
              ],
              const SizedBox(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 10,
                children: [
                  for (final p in WeeklyGoal.presets)
                    chip('$p $unit', selected: !_custom && _preset == p, onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _preset = p;
                        _custom = false;
                        _invalid = false;
                      });
                    }),
                  chip(l10n.goalCustom, selected: _custom, onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _custom = true);
                  }),
                ],
              ),
              if (_custom) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _customController,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                  decoration: InputDecoration(
                    hintText: l10n.goalCustomHint(unit),
                    suffixText: unit,
                    errorText: _invalid ? l10n.goalInvalid(unit) : null,
                  ),
                  onChanged: (_) {
                    if (_invalid) setState(() => _invalid = false);
                  },
                  onSubmitted: (_) => _save(),
                ),
              ],
              const SizedBox(height: 20),
              PrimaryButton(text: l10n.goalSave, isLoading: _saving, onPressed: _saving ? () {} : _save),
              if (goal != null) ...[
                const SizedBox(height: 6),
                TextButton(onPressed: _saving ? null : _remove, child: Text(l10n.goalRemove)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
