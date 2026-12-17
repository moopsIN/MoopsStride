import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stride/core/database/local_db.dart';
import 'package:stride/features/sync/providers/sync_engine.dart';

class ProfileState {
  final String goal;
  final String experienceLevel;
  final String gender;
  final int age;
  final double height;
  final double weight;
  final String activityLevel;

  /// Weekly distance goal in metres, or null for none. Synced with the
  /// account like the rest of the profile.
  final double? weeklyGoalMeters;
  final bool isLoading;
  final bool isSaving;
  final bool hasError;

  ProfileState({
    this.goal = '',
    this.experienceLevel = '',
    this.gender = '',
    this.age = 25,
    this.height = 170.0,
    this.weight = 70.0,
    this.activityLevel = '',
    this.weeklyGoalMeters,
    this.isLoading = true,
    this.isSaving = false,
    this.hasError = false,
  });

  ProfileState copyWith({
    String? goal,
    String? experienceLevel,
    String? gender,
    int? age,
    double? height,
    double? weight,
    String? activityLevel,
    double? weeklyGoalMeters,
    bool clearWeeklyGoal = false,
    bool? isLoading,
    bool? isSaving,
    bool? hasError,
  }) {
    return ProfileState(
      goal: goal ?? this.goal,
      experienceLevel: experienceLevel ?? this.experienceLevel,
      gender: gender ?? this.gender,
      age: age ?? this.age,
      height: height ?? this.height,
      weight: weight ?? this.weight,
      activityLevel: activityLevel ?? this.activityLevel,
      weeklyGoalMeters: clearWeeklyGoal ? null : (weeklyGoalMeters ?? this.weeklyGoalMeters),
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      hasError: hasError ?? this.hasError,
    );
  }
}

class ProfileNotifier extends AsyncNotifier<ProfileState> {
  @override
  Future<ProfileState> build() async {
    return _loadProfile();
  }

  Future<ProfileState> _loadProfile() async {
    final data = await LocalDatabase.instance.getUserProfile();
    if (data != null) {
      return ProfileState(
        goal: data['goal'] as String? ?? '',
        experienceLevel: data['experience_level'] as String? ?? '',
        gender: data['gender'] as String? ?? '',
        age: data['age'] as int? ?? 25,
        height: (data['height'] as num?)?.toDouble() ?? 170.0,
        weight: (data['weight'] as num?)?.toDouble() ?? 70.0,
        activityLevel: data['activity_level'] as String? ?? '',
        weeklyGoalMeters: _goal(data['weekly_goal_m']),
        isLoading: false,
      );
    }
    return ProfileState(isLoading: false);
  }

  Future<void> reload() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() => _loadProfile());
  }

  /// Sets (or with null, removes) the weekly goal. Last edit wins across
  /// devices, like the rest of the profile. A guest's goal stays local.
  Future<bool> setWeeklyGoal(double? meters) async {
    final goal = meters != null && meters > 0 ? meters : null;
    try {
      await LocalDatabase.instance.updateUserProfile({'weekly_goal_m': goal});
    } catch (e) {
      return false;
    }
    final current = state.value ?? ProfileState(isLoading: false);
    state = AsyncData(goal == null
        ? current.copyWith(clearWeeklyGoal: true)
        : current.copyWith(weeklyGoalMeters: goal));
    ref.read(syncEngineProvider).syncUnsyncedActivities();
    return true;
  }

  Future<bool> updateProfile({
    required String goal,
    required String experienceLevel,
    required String gender,
    required int age,
    required double height,
    required double weight,
    required String activityLevel,
  }) async {
    final currentState = state.value;
    if (currentState == null) return false;

    state = AsyncData(currentState.copyWith(isSaving: true, hasError: false));

    try {
      await LocalDatabase.instance.updateUserProfile({
        'goal': goal,
        'experience_level': experienceLevel,
        'gender': gender,
        'age': age,
        'height': height,
        'weight': weight,
        'activity_level': activityLevel,
      });

      state = AsyncData(currentState.copyWith(
        goal: goal,
        experienceLevel: experienceLevel,
        gender: gender,
        age: age,
        height: height,
        weight: weight,
        activityLevel: activityLevel,
        isSaving: false,
      ));
      ref.read(syncEngineProvider).syncUnsyncedActivities();
      return true;
    } catch (e) {
      state = AsyncData(currentState.copyWith(isSaving: false, hasError: true));
      return false;
    }
  }
}

double? _goal(Object? value) => value is num && value > 0 ? value.toDouble() : null;

final profileProvider = AsyncNotifierProvider<ProfileNotifier, ProfileState>(() {
  return ProfileNotifier();
});
