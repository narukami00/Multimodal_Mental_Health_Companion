import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models/daily_features.dart';
import '../../domain/footprint/sol_usage_hint_policy.dart';
import '../goals/goals_controller.dart';
import '../profile/profile_controller.dart';
import 'phone_patterns_controller.dart';

/// Bridges stored daily phone features, goals, and consent into a synchronous
/// `hintForSession()` call used by `CompanionMemoryContext.payload()`.
///
/// Caches recent rows in memory and refreshes whenever phone patterns or goals
/// change, while persisting only lightweight cooldown timestamps in
/// `footprint.solHintState.v1`.
class SolUsageHintController {
  SolUsageHintController({
    required SharedPreferences preferences,
    required PhonePatternsController phonePatterns,
    required ProfileController profileController,
    GoalsController? goalsController,
    DateTime Function()? clock,
    double Function()? nextRoll,
  }) : _preferences = preferences,
       _phonePatterns = phonePatterns,
       _profileController = profileController,
       _goalsController = goalsController,
       _clock = clock ?? DateTime.now,
       _nextRoll = nextRoll ?? math.Random().nextDouble {
    _state = _readState();
    _phonePatterns.addListener(_onUpstreamChanged);
    _goalsController?.addListener(_onUpstreamChanged);
  }

  static const stateKey = 'footprint.solHintState.v1';

  final SharedPreferences _preferences;
  final PhonePatternsController _phonePatterns;
  final ProfileController _profileController;
  final GoalsController? _goalsController;
  final DateTime Function() _clock;
  final double Function() _nextRoll;

  List<DailyFeatures> _cachedRows = const [];
  SolUsageHintState _state = SolUsageHintState.empty;

  /// Loads the latest daily feature rows into memory so `hintForSession` can
  /// evaluate synchronously during `session.configure`.
  Future<void> refresh() async {
    _cachedRows = await _phonePatterns.storedDays();
  }

  void _onUpstreamChanged() {
    if (!_phonePatterns.sharesHintsWithSol && _state.activeHintText != null) {
      _state = _state.copyWith(clearActive: true);
      unawaited(_writeState(_state));
    }
    unawaited(refresh());
  }

  /// Returns an ephemeral hint string for Sol's current session, or null when
  /// consent is off, preconditions aren't met, on cooldown, or the random roll
  /// decides to stay quiet.
  String? hintForSession() {
    if (!_phonePatterns.sharesHintsWithSol) return null;

    final decision = evaluateSolUsageHint(
      hintsEnabled: _phonePatterns.sharesHintsWithSol,
      keepsAppNames: _phonePatterns.keepsAppNames,
      rows: _cachedRows,
      goals: _goalsController?.goals ?? const [],
      restDays: _profileController.profile.restDays.toSet(),
      now: _clock(),
      state: _state,
      nextRoll: _nextRoll,
    );
    if (decision.stateChanged) {
      _state = decision.nextState;
      unawaited(_writeState(_state));
    }
    return decision.hint?.text;
  }

  SolUsageHintState _readState() {
    final raw = _preferences.getString(stateKey);
    if (raw == null || raw.isEmpty) return SolUsageHintState.empty;
    try {
      return SolUsageHintState.fromMap(jsonDecode(raw));
    } catch (_) {
      return SolUsageHintState.empty;
    }
  }

  Future<void> _writeState(SolUsageHintState state) async {
    try {
      await _preferences.setString(stateKey, jsonEncode(state.toMap()));
    } catch (_) {
      // Best-effort device-local cache; never interrupt chat configuration.
    }
  }

  void dispose() {
    _phonePatterns.removeListener(_onUpstreamChanged);
    _goalsController?.removeListener(_onUpstreamChanged);
  }
}
