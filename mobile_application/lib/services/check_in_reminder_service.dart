import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../domain/rhythm/reminder_lapse_policy.dart';
import '../domain/rhythm/reminder_schedule.dart';
import '../domain/rhythm/reminder_wording.dart';
import 'quick_reply_inbox.dart';

/// The status-bar mark (a flat white silhouette of the app icon) and the accent
/// Android tints it with. Shared by every notification the app posts.
const notificationIcon = 'ic_stat_solace';
const notificationColor = Color(0xFFFFB534);

/// Result of trying to schedule the daily reminder.
enum ReminderScheduleOutcome {
  /// Registered with the OS. Android may deliver it a little late.
  scheduled,

  /// The user has notifications switched off for Solace.
  notificationsDisabled,

  /// Scheduling genuinely failed; the reason is in [ReminderScheduleResult.error].
  failed,
}

/// What actually happened, so the UI can be honest rather than optimistic.
class ReminderScheduleResult {
  const ReminderScheduleResult(this.outcome, {this.error});

  final ReminderScheduleOutcome outcome;
  final String? error;

  bool get isScheduled => outcome == ReminderScheduleOutcome.scheduled;
}

/// Schedules the gentle daily check-in reminder.
///
/// Scheduling is deliberately inexact. A wellbeing nudge does not need to be
/// punctual, and asking for exact alarms would make Android treat it as one.
/// The system may therefore deliver it a few minutes late, which is fine.
///
/// Two things this deliberately does *not* do:
/// - it never schedules against a timezone it could not resolve, because doing
///   so silently fires the reminder hours away from the chosen time;
/// - it never reports success when nothing was scheduled, because a reminder
///   that quietly does not arrive is worse than one that admits it failed.
class CheckInReminderService {
  CheckInReminderService._();

  static final CheckInReminderService instance = CheckInReminderService._();

  /// Identifier for the single daily reminder notification.
  static const reminderNotificationId = 1001;

  /// One id per day of the reminder run (see [ReminderSchedule.upcomingRun]). 1001 is the old repeating reminder,
  /// still cancelled so an install upgraded from it does not keep both.
  static final reminderRunIds = List<int>.generate(ReminderLapsePolicy.lapseDays, (i) => 1100 + i);

  /// Identifier used for the on-demand test notification.
  static const testNotificationId = 1002;

  /// One-off idea pushes for the next few days, one id per day ahead.
  static const ideaNotificationIds = [2001, 2002, 2003];

  static const ideaChannelId = 'solace_idea';
  static const ideaChannelName = 'Ideas for today';
  static const ideaChannelDescription =
      'An occasional nudge that a gentle idea is waiting.';

  /// Dedicated channel so check-in reminders carry their own visual weight.
  static const channelId = 'solace_check_in_reminder';
  static const channelName = 'Check-in reminders';
  static const channelDescription =
      'A gentle daily reminder to check in with yourself.';

  static const _title = 'Solace';

  /// One word is a complete check-in, so the nudge asks for one word.
  static const _body = 'How are you, in one word?';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  /// Whether the platform timezone was resolved. Scheduling is refused when it
  /// was not, rather than falling back to UTC and firing at the wrong hour.
  bool _timezoneResolved = false;

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  /// Properties of the reminder notification, shared by every path.
  static const _notificationDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      icon: notificationIcon,
      color: notificationColor,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      // On a locked screen Android shows its own placeholder instead of the line.
      visibility: NotificationVisibility.private,
      actions: [
        // Answer from the notification itself. The words are only held there; the app saves them when it is next
        // open (see QuickReplyInbox).
        AndroidNotificationAction(
          quickReplyActionId,
          'Reply',
          inputs: [AndroidNotificationActionInput(label: 'One word is enough')],
        ),
      ],
    ),
  );

  /// Prepares timezone data, the plugin and the check-in channel.
  ///
  /// Failures are reported rather than hidden: [_initialized] stays false so a
  /// later call retries instead of pretending everything is fine.
  Future<bool> initialize() async {
    if (_initialized) return true;

    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
      _timezoneResolved = true;
    } catch (error) {
      _timezoneResolved = false;
      debugPrint('CheckInReminderService timezone warning: $error');
    }

    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings(notificationIcon),
        ),
        onDidReceiveBackgroundNotificationResponse: quickReplyBackground,
      );
      await _android?.createNotificationChannel(
        const AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDescription,
        ),
      );
      await _android?.createNotificationChannel(
        const AndroidNotificationChannel(
          ideaChannelId,
          ideaChannelName,
          description: ideaChannelDescription,
          importance: Importance.low,
        ),
      );
    } catch (error) {
      debugPrint('CheckInReminderService init failed: $error');
      return false;
    }

    _initialized = true;
    return true;
  }

  /// Whether the OS is currently allowing Solace to post notifications.
  ///
  /// A null answer is treated as "no": on Android 13+ that means the runtime
  /// permission has not been granted.
  Future<bool> notificationsEnabled() async {
    if (!await initialize()) return false;
    try {
      return await _android?.areNotificationsEnabled() ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Asks for the Android 13+ notification permission.
  Future<bool> requestPermission() async {
    if (!await initialize()) return false;
    try {
      await _android?.requestNotificationsPermission();
    } catch (error) {
      debugPrint('CheckInReminderService permission warning: $error');
    }
    // Ask the OS what it actually decided rather than trusting the dialog.
    return notificationsEnabled();
  }

  /// Schedules, replacing any existing reminder, at [minutesPastMidnight].
  ///
  /// The line shown is chosen when this runs (see [ReminderWording]): the app calls it on every launch, so the wording
  /// changes from day to day while the app is in use, and stays steady on the days it is not opened.
  Future<ReminderScheduleResult> scheduleDaily({
    required int minutesPastMidnight,
    String? displayName,
  }) async {
    if (!await initialize()) {
      return const ReminderScheduleResult(
        ReminderScheduleOutcome.failed,
        error: 'Notifications could not be initialised.',
      );
    }

    if (!_timezoneResolved) {
      // Refuse rather than schedule against the wrong zone.
      return const ReminderScheduleResult(
        ReminderScheduleOutcome.failed,
        error: 'The device time zone could not be read.',
      );
    }

    if (!await notificationsEnabled()) {
      return const ReminderScheduleResult(
        ReminderScheduleOutcome.notificationsDisabled,
      );
    }

    await cancel();

    // A run of single reminders, not one repeating alarm: if the app is not opened again they run out after the
    // lapse period, so someone who has drifted away stops being nudged without the app having to be running.
    final run = ReminderSchedule.upcomingRun(
      minutesPastMidnight,
      days: ReminderLapsePolicy.lapseDays,
      now: tz.TZDateTime.now(tz.local),
    );
    try {
      for (var i = 0; i < run.length && i < reminderRunIds.length; i++) {
        final day = run[i];
        final at = tz.TZDateTime(tz.local, day.year, day.month, day.day, day.hour, day.minute);
        await _plugin.zonedSchedule(
          id: reminderRunIds[i],
          title: _title,
          body: ReminderWording.body(minutesPastMidnight: minutesPastMidnight, day: at, name: displayName),
          scheduledDate: at,
          notificationDetails: _notificationDetails,
          // Inexact on purpose: a nudge, not an alarm. Android may shift this by
          // a few minutes, which is an acceptable trade for not asking for the
          // exact-alarm permission.
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      }
    } catch (error) {
      debugPrint('CheckInReminderService schedule failed: $error');
      return ReminderScheduleResult(
        ReminderScheduleOutcome.failed,
        error: '$error',
      );
    }

    // Confirm something is genuinely registered before claiming success.
    if (!await isRegistered()) {
      return const ReminderScheduleResult(
        ReminderScheduleOutcome.failed,
        error: 'The reminder was not registered by Android.',
      );
    }

    return const ReminderScheduleResult(ReminderScheduleOutcome.scheduled);
  }

  /// Whether the reminder is actually registered with the OS.
  Future<bool> isRegistered() async {
    if (!_initialized) return false;
    try {
      final pending = await _plugin.pendingNotificationRequests();
      return pending.any((request) => reminderRunIds.contains(request.id));
    } catch (_) {
      return false;
    }
  }

  /// Cancels the daily reminder if one is scheduled.
  Future<void> cancel() async {
    if (!_initialized) return;
    try {
      await _plugin.cancel(id: reminderNotificationId);
      for (final id in reminderRunIds) {
        await _plugin.cancel(id: id);
      }
    } catch (error) {
      debugPrint('CheckInReminderService cancel warning: $error');
    }
  }

  /// Cancels every scheduled or active notification from Solace (daily reminder,
  /// idea pushes, and habit reminders).
  Future<void> cancelAllNotifications() async {
    if (!await initialize()) return;
    try {
      await _plugin.cancelAll();
    } catch (error) {
      debugPrint('CheckInReminderService cancelAll warning: $error');
    }
  }

  /// Shows the reminder immediately, so delivery can be confirmed on the spot.
  ///
  /// Returns false when notifications are switched off or posting failed.
  Future<bool> showTestNotification() async {
    if (!await initialize()) return false;
    if (!await notificationsEnabled()) return false;

    try {
      await _plugin.show(
        id: testNotificationId,
        title: _title,
        body: _body,
        notificationDetails: _notificationDetails,
      );
      return true;
    } catch (error) {
      debugPrint('CheckInReminderService test notification failed: $error');
      return false;
    }
  }

  /// Idea push copy. Local scheduling happens before the engine picks anything,
  /// so this cannot name the idea; it only says one is waiting.
  static const _ideaBody = 'A gentle idea is waiting for you today.';

  /// Replaces every scheduled idea push with exactly [times].
  ///
  /// Always cancels first, so a plan that has shrunk (the user came back, turned
  /// the setting off, or already saw today's idea) never leaves a stale push
  /// behind. `private` visibility means a locked, secure screen shows Android's
  /// redacted placeholder instead of the text, which matters once a later
  /// version carries the idea's own title. Returns false if nothing could be
  /// scheduled for a reason the caller might want to know about.
  Future<bool> syncIdeaPushes(List<DateTime> times) async {
    if (!await initialize()) return false;
    for (final id in ideaNotificationIds) {
      try {
        await _plugin.cancel(id: id);
      } catch (error) {
        debugPrint('CheckInReminderService idea cancel warning: $error');
      }
    }
    if (times.isEmpty) return true;
    if (!_timezoneResolved || !await notificationsEnabled()) return false;

    var ok = true;
    for (var i = 0; i < times.length && i < ideaNotificationIds.length; i++) {
      try {
        await _plugin.zonedSchedule(
          id: ideaNotificationIds[i],
          title: _title,
          body: _ideaBody,
          scheduledDate: tz.TZDateTime.from(times[i], tz.local),
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              ideaChannelId,
              ideaChannelName,
              channelDescription: ideaChannelDescription,
              icon: notificationIcon,
              color: notificationColor,
              importance: Importance.low,
              priority: Priority.low,
              visibility: NotificationVisibility.private,
            ),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      } catch (error) {
        debugPrint('CheckInReminderService idea schedule failed: $error');
        ok = false;
      }
    }
    return ok;
  }
}
