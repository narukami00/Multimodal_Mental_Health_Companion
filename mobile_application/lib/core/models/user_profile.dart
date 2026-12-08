import 'country_resources.dart';
import 'emergency_contact.dart';
import 'sleep_window.dart';

enum QuizBlock { erqS, gad7, phq9 }

class UserProfile {
  const UserProfile({
    this.preferredActivities = const [],
    this.constraints = const [],
    this.interactionPreferences = const [],
    this.neverSuggest = const [],
    this.preferencesCompleted = false,
    this.skippedBlocks = const [],
    this.erqSAnswers = const {},
    this.gad7Answers = const {},
    this.phq9Answers = const {},
    this.baselineCompletedAt,
    this.displayName,
    this.avatarPath,
    this.hapticsEnabled = true,
    this.ambientAudioEnabled = false,
    this.paletteId = defaultPaletteId,
    this.firstRunAt,
    this.reminderEnabled = false,
    this.reminderMinutes = defaultReminderMinutes,
    this.ideaPushEnabled = false,
    this.quietHoursEnabled = false,
    this.quietStartMinutes = defaultQuietStartMinutes,
    this.quietEndMinutes = defaultQuietEndMinutes,
    this.emergencyContacts = const [],
    this.restDays = const [],
    this.activeDays = const [],
    this.welcomeBackShownAt,
    this.lastActiveAt,
    this.recapSeenWeek,
    this.sleepStartMinutes,
    this.sleepEndMinutes,
    this.sleepHoursSkipped = false,
    this.weekendSleepDiffers = false,
    this.weekendSleepStartMinutes,
    this.weekendSleepEndMinutes,
    this.featureRetentionDays = defaultFeatureRetentionDays,
    this.patternPromptsMuted = false,
    this.momentPromptsMuted = false,
    this.countryCode = CountryResources.defaultCode,
    this.customEmergencyNumber,
  });

  /// How long derived daily features are kept, unless the user changes it.
  static const defaultFeatureRetentionDays = 180;

  /// Identifier of the default colour palette.
  static const defaultPaletteId = 'warmCream';

  /// Default daily reminder time, 8:30 PM, as minutes past midnight.
  static const defaultReminderMinutes = 20 * 60 + 30;

  /// Where the quiet-hours pickers start when first switched on. Quiet hours
  /// themselves are off until chosen: any default is a guess about someone's
  /// sleep, and guessing too early wakes them.
  static const defaultQuietStartMinutes = 22 * 60;
  static const defaultQuietEndMinutes = 7 * 60;

  final List<String> preferredActivities;
  final List<String> constraints;
  final List<String> interactionPreferences;
  final List<String> neverSuggest;
  final bool preferencesCompleted;
  final List<String> skippedBlocks;
  final Map<String, int> erqSAnswers;
  final Map<String, int> gad7Answers;
  final Map<String, int> phq9Answers;
  final DateTime? baselineCompletedAt;

  /// User-chosen display name. Null until the user sets one from the You tab.
  final String? displayName;

  /// Absolute path to a user-picked profile photo in app-private storage.
  final String? avatarPath;

  /// Whether gentle haptic feedback is enabled across the app.
  final bool hapticsEnabled;

  /// Whether ambient breath audio may play during grounding and pause moments.
  final bool ambientAudioEnabled;

  /// Identifier of the active colour palette (see `SolaceColors`).
  final String paletteId;

  /// First launch time, used to show an honest "member since" date.
  final DateTime? firstRunAt;

  /// Whether the daily check-in reminder is scheduled.
  final bool reminderEnabled;

  /// Reminder time as minutes past midnight.
  final int reminderMinutes;

  /// Whether a gentle idea may be pushed as a notification. Off until chosen.
  final bool ideaPushEnabled;

  /// A sleep window during which idea pushes are held back. It never affects
  /// the check-in reminder: a time the user picked is always honoured. The
  /// window may cross midnight, so [quietStartMinutes] can exceed
  /// [quietEndMinutes].
  final bool quietHoursEnabled;
  final int quietStartMinutes;
  final int quietEndMinutes;

  /// Support contacts the user has chosen to keep. At most one is the ICE
  /// (in-case-of-emergency) contact.
  final List<EmergencyContact> emergencyContacts;

  /// Days the user has declared as rest, as local `yyyy-MM-dd` keys.
  ///
  /// Rest is a choice the user owns; nothing ever infers it, caps it, or
  /// rewards it.
  final List<String> restDays;

  /// The days ('yyyy-MM-dd', oldest first) the app was opened, newest kept up to [UserProfile.maxActiveDays]. The
  /// getting-to-know-you period counts these, so a fortnight away does not use it up.
  final List<String> activeDays;

  static const maxActiveDays = 90;

  /// When the welcome-back line was last shown, so a lapse surfaces it once.
  final DateTime? welcomeBackShownAt;

  /// When the app was last opened or brought back to the front. Together with the last check-in it says how long
  /// someone has really been away: a person who only talks with Sol is still around.
  final DateTime? lastActiveAt;

  /// The Monday ('yyyy-MM-dd') of the newest week whose recap was opened or dismissed on Today, so it is offered once.
  final String? recapSeenWeek;

  /// The user's usual sleep hours, as minutes past midnight. Null until chosen:
  /// any default is a guess about someone's sleep, so none is offered. The pair
  /// may cross midnight.
  final int? sleepStartMinutes;
  final int? sleepEndMinutes;

  /// The user chose not to say. Counts as an answer, never as a gap.
  final bool sleepHoursSkipped;

  /// Whether weekend sleep differs from the usual hours. The weekend pair is
  /// kept even while this is off, so switching it back on restores it.
  final bool weekendSleepDiffers;
  final int? weekendSleepStartMinutes;
  final int? weekendSleepEndMinutes;

  /// Days of derived daily features kept before they are pruned.
  final int featureRetentionDays;

  /// Whether the person has turned off being asked "anything going on?" when
  /// their days look different. On by default; asking is a nudge, so it is theirs
  /// to switch off.
  final bool patternPromptsMuted;

  /// Whether the person has turned off "Want me to remember this?". Off by
  /// default for the asking, never for the remembering: nothing is kept unasked.
  final bool momentPromptsMuted;

  /// Where the person is based (ISO 3166-1 alpha-2, `ZZ` = somewhere else). Decides the
  /// local emergency number and listening line in Support. Bangladesh until changed.
  final String countryCode;

  /// User-typed local emergency number when [countryCode] is `ZZ` (e.g. `911`, `112`).
  final String? customEmergencyNumber;

  /// Whether the user has given usual sleep hours.
  bool get sleepHoursSet => sleepStartMinutes != null && sleepEndMinutes != null;

  /// Whether the sleep question has been answered, by choosing hours or by
  /// skipping.
  bool get sleepHoursAnswered => sleepHoursSet || sleepHoursSkipped;

  /// The sleep window for a night that starts on a weekend when [weekend] is
  /// true. Falls back to the usual hours when weekends do not differ or the
  /// weekend pair is incomplete, and is null when no hours were given.
  ///
  /// Which nights are "weekend" is the caller's call: it depends on the
  /// person's own week, not on a fixed calendar rule.
  SleepWindow? sleepWindowFor({required bool weekend}) {
    if (weekend &&
        weekendSleepDiffers &&
        weekendSleepStartMinutes != null &&
        weekendSleepEndMinutes != null) {
      return SleepWindow(
        startMinutes: weekendSleepStartMinutes!,
        endMinutes: weekendSleepEndMinutes!,
      );
    }
    if (!sleepHoursSet) return null;
    return SleepWindow(
      startMinutes: sleepStartMinutes!,
      endMinutes: sleepEndMinutes!,
    );
  }

  bool get hasPreferences => preferredActivities.isNotEmpty;
  bool get erqSComplete => erqSAnswers.length == 6;
  bool get gad7Complete => gad7Answers.length == 7;
  bool get phq9Complete => phq9Answers.length == 9;
  bool get erqSSkipped => skippedBlocks.contains(QuizBlock.erqS.name);
  bool get gad7Skipped => skippedBlocks.contains(QuizBlock.gad7.name);
  bool get phq9Skipped => skippedBlocks.contains(QuizBlock.phq9.name);
  bool get baselineComplete =>
      preferencesCompleted &&
      (erqSComplete || erqSSkipped) &&
      (gad7Complete || gad7Skipped) &&
      (phq9Complete || phq9Skipped);

  UserProfile copyWith({
    List<String>? preferredActivities,
    List<String>? constraints,
    List<String>? interactionPreferences,
    List<String>? neverSuggest,
    bool? preferencesCompleted,
    List<String>? skippedBlocks,
    Map<String, int>? erqSAnswers,
    Map<String, int>? gad7Answers,
    Map<String, int>? phq9Answers,
    DateTime? baselineCompletedAt,
    bool clearBaselineCompletedAt = false,
    String? displayName,
    String? avatarPath,
    bool clearDisplayName = false,
    bool clearAvatarPath = false,
    bool? hapticsEnabled,
    bool? ambientAudioEnabled,
    String? paletteId,
    DateTime? firstRunAt,
    bool? reminderEnabled,
    int? reminderMinutes,
    bool? ideaPushEnabled,
    bool? quietHoursEnabled,
    int? quietStartMinutes,
    int? quietEndMinutes,
    List<EmergencyContact>? emergencyContacts,
    List<String>? restDays,
    List<String>? activeDays,
    DateTime? welcomeBackShownAt,
    DateTime? lastActiveAt,
    String? recapSeenWeek,
    int? sleepStartMinutes,
    int? sleepEndMinutes,
    bool? sleepHoursSkipped,
    bool? weekendSleepDiffers,
    int? weekendSleepStartMinutes,
    int? weekendSleepEndMinutes,
    int? featureRetentionDays,
    bool? patternPromptsMuted,
    bool? momentPromptsMuted,
    String? countryCode,
    String? customEmergencyNumber,
    bool clearCustomEmergencyNumber = false,
  }) {
    return UserProfile(
      preferredActivities: preferredActivities ?? this.preferredActivities,
      constraints: constraints ?? this.constraints,
      interactionPreferences:
          interactionPreferences ?? this.interactionPreferences,
      neverSuggest: neverSuggest ?? this.neverSuggest,
      preferencesCompleted: preferencesCompleted ?? this.preferencesCompleted,
      skippedBlocks: skippedBlocks ?? this.skippedBlocks,
      erqSAnswers: erqSAnswers ?? this.erqSAnswers,
      gad7Answers: gad7Answers ?? this.gad7Answers,
      phq9Answers: phq9Answers ?? this.phq9Answers,
      baselineCompletedAt: clearBaselineCompletedAt ? null : (baselineCompletedAt ?? this.baselineCompletedAt),
      displayName: clearDisplayName ? null : (displayName ?? this.displayName),
      avatarPath: clearAvatarPath ? null : (avatarPath ?? this.avatarPath),
      hapticsEnabled: hapticsEnabled ?? this.hapticsEnabled,
      ambientAudioEnabled: ambientAudioEnabled ?? this.ambientAudioEnabled,
      paletteId: paletteId ?? this.paletteId,
      firstRunAt: firstRunAt ?? this.firstRunAt,
      reminderEnabled: reminderEnabled ?? this.reminderEnabled,
      reminderMinutes: reminderMinutes ?? this.reminderMinutes,
      ideaPushEnabled: ideaPushEnabled ?? this.ideaPushEnabled,
      quietHoursEnabled: quietHoursEnabled ?? this.quietHoursEnabled,
      quietStartMinutes: quietStartMinutes ?? this.quietStartMinutes,
      quietEndMinutes: quietEndMinutes ?? this.quietEndMinutes,
      emergencyContacts: emergencyContacts ?? this.emergencyContacts,
      restDays: restDays ?? this.restDays,
      activeDays: activeDays ?? this.activeDays,
      welcomeBackShownAt: welcomeBackShownAt ?? this.welcomeBackShownAt,
      lastActiveAt: lastActiveAt ?? this.lastActiveAt,
      recapSeenWeek: recapSeenWeek ?? this.recapSeenWeek,
      sleepStartMinutes: sleepStartMinutes ?? this.sleepStartMinutes,
      sleepEndMinutes: sleepEndMinutes ?? this.sleepEndMinutes,
      sleepHoursSkipped: sleepHoursSkipped ?? this.sleepHoursSkipped,
      weekendSleepDiffers: weekendSleepDiffers ?? this.weekendSleepDiffers,
      weekendSleepStartMinutes:
          weekendSleepStartMinutes ?? this.weekendSleepStartMinutes,
      weekendSleepEndMinutes:
          weekendSleepEndMinutes ?? this.weekendSleepEndMinutes,
      featureRetentionDays: featureRetentionDays ?? this.featureRetentionDays,
      patternPromptsMuted: patternPromptsMuted ?? this.patternPromptsMuted,
      momentPromptsMuted: momentPromptsMuted ?? this.momentPromptsMuted,
      countryCode: countryCode ?? this.countryCode,
      customEmergencyNumber: clearCustomEmergencyNumber
          ? null
          : (customEmergencyNumber ?? this.customEmergencyNumber),
    );
  }

  Map<String, Object?> toMap() {
    return {
      'preferredActivities': preferredActivities,
      'constraints': constraints,
      'interactionPreferences': interactionPreferences,
      'neverSuggest': neverSuggest,
      'preferencesCompleted': preferencesCompleted,
      'skippedBlocks': skippedBlocks,
      'erqSAnswers': erqSAnswers,
      'gad7Answers': gad7Answers,
      'phq9Answers': phq9Answers,
      'baselineCompletedAt': baselineCompletedAt?.toIso8601String(),
      'displayName': displayName,
      'avatarPath': avatarPath,
      'hapticsEnabled': hapticsEnabled,
      'ambientAudioEnabled': ambientAudioEnabled,
      'paletteId': paletteId,
      'firstRunAt': firstRunAt?.toIso8601String(),
      'reminderEnabled': reminderEnabled,
      'reminderMinutes': reminderMinutes,
      'ideaPushEnabled': ideaPushEnabled,
      'quietHoursEnabled': quietHoursEnabled,
      'quietStartMinutes': quietStartMinutes,
      'quietEndMinutes': quietEndMinutes,
      'emergencyContacts': emergencyContacts
          .map((contact) => contact.toMap())
          .toList(),
      'restDays': restDays,
      'activeDays': activeDays,
      'welcomeBackShownAt': welcomeBackShownAt?.toIso8601String(),
      'lastActiveAt': lastActiveAt?.toIso8601String(),
      'recapSeenWeek': recapSeenWeek,
      'sleepStartMinutes': sleepStartMinutes,
      'sleepEndMinutes': sleepEndMinutes,
      'sleepHoursSkipped': sleepHoursSkipped,
      'weekendSleepDiffers': weekendSleepDiffers,
      'weekendSleepStartMinutes': weekendSleepStartMinutes,
      'weekendSleepEndMinutes': weekendSleepEndMinutes,
      'featureRetentionDays': featureRetentionDays,
      'patternPromptsMuted': patternPromptsMuted,
      'momentPromptsMuted': momentPromptsMuted,
      'countryCode': countryCode,
      'customEmergencyNumber': customEmergencyNumber,
    };
  }

  factory UserProfile.fromMap(Map<String, dynamic> map) {
    return UserProfile(
      preferredActivities: _strings(map['preferredActivities']),
      constraints: _strings(map['constraints']),
      interactionPreferences: _strings(map['interactionPreferences']),
      neverSuggest: _strings(map['neverSuggest']),
      preferencesCompleted: map['preferencesCompleted'] as bool? ?? false,
      skippedBlocks: _strings(map['skippedBlocks']),
      erqSAnswers: _answers(map['erqSAnswers']),
      gad7Answers: _answers(map['gad7Answers']),
      phq9Answers: _answers(map['phq9Answers']),
      baselineCompletedAt: DateTime.tryParse(
        map['baselineCompletedAt'] as String? ?? '',
      ),
      displayName: _nonEmpty(map['displayName']),
      avatarPath: _nonEmpty(map['avatarPath']),
      hapticsEnabled: map['hapticsEnabled'] as bool? ?? true,
      ambientAudioEnabled: map['ambientAudioEnabled'] as bool? ?? false,
      paletteId: _nonEmpty(map['paletteId']) ?? defaultPaletteId,
      firstRunAt: DateTime.tryParse(map['firstRunAt'] as String? ?? ''),
      reminderEnabled: map['reminderEnabled'] as bool? ?? false,
      reminderMinutes:
          (map['reminderMinutes'] as num?)?.toInt() ?? defaultReminderMinutes,
      ideaPushEnabled: map['ideaPushEnabled'] as bool? ?? false,
      quietHoursEnabled: map['quietHoursEnabled'] as bool? ?? false,
      quietStartMinutes:
          (map['quietStartMinutes'] as num?)?.toInt() ??
          defaultQuietStartMinutes,
      quietEndMinutes:
          (map['quietEndMinutes'] as num?)?.toInt() ?? defaultQuietEndMinutes,
      emergencyContacts: _contacts(map['emergencyContacts']),
      restDays: _strings(map['restDays']),
      activeDays: _strings(map['activeDays']),
      welcomeBackShownAt: DateTime.tryParse(
        map['welcomeBackShownAt'] as String? ?? '',
      ),
      lastActiveAt: DateTime.tryParse(map['lastActiveAt'] as String? ?? ''),
      recapSeenWeek: map['recapSeenWeek'] as String?,
      sleepStartMinutes: _minuteOfDay(map['sleepStartMinutes']),
      sleepEndMinutes: _minuteOfDay(map['sleepEndMinutes']),
      sleepHoursSkipped: map['sleepHoursSkipped'] as bool? ?? false,
      weekendSleepDiffers: map['weekendSleepDiffers'] as bool? ?? false,
      weekendSleepStartMinutes: _minuteOfDay(map['weekendSleepStartMinutes']),
      weekendSleepEndMinutes: _minuteOfDay(map['weekendSleepEndMinutes']),
      featureRetentionDays: _retentionDays(map['featureRetentionDays']),
      patternPromptsMuted: map['patternPromptsMuted'] as bool? ?? false,
      momentPromptsMuted: map['momentPromptsMuted'] as bool? ?? false,
      countryCode:
          _nonEmpty(map['countryCode'])?.toUpperCase() ??
          CountryResources.defaultCode,
      customEmergencyNumber: _nonEmpty(map['customEmergencyNumber']),
    );
  }

  /// A stored minute-of-day, or null when absent or out of range.
  static int? _minuteOfDay(Object? value) {
    if (value is! num) return null;
    final minute = value.toInt();
    return minute >= 0 && minute < SleepWindow.minutesPerDay ? minute : null;
  }

  static int _retentionDays(Object? value) {
    if (value is! num) return defaultFeatureRetentionDays;
    final days = value.toInt();
    return days > 0 ? days : defaultFeatureRetentionDays;
  }

  /// Reads stored contacts, skipping malformed or incomplete entries.
  static List<EmergencyContact> _contacts(Object? value) {
    final list = value as List<dynamic>? ?? const [];
    return [
      for (final entry in list)
        if (entry is Map)
          EmergencyContact.fromMap(Map<String, dynamic>.from(entry)),
    ].where((contact) => contact.id.isNotEmpty).toList();
  }

  /// Returns a trimmed string, or null when absent or blank.
  static String? _nonEmpty(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static List<String> _strings(Object? value) {
    return (value as List<dynamic>? ?? const []).whereType<String>().toList();
  }

  static Map<String, int> _answers(Object? value) {
    final map = value as Map<dynamic, dynamic>?;
    if (map == null) return {};
    return {
      for (final entry in map.entries)
        if (entry.key is String && entry.value is num)
          entry.key as String: (entry.value as num).toInt(),
    };
  }
}
