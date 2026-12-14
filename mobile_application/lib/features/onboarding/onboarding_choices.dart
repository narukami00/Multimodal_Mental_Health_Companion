import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/theme/app_theme.dart';
import '../consent/consent_controller.dart';
import '../footprint/phone_patterns_controller.dart';
import '../profile/profile_controller.dart';

/// The "what may Solace read" choices shown in onboarding. They are the same switches as in Permissions & privacy,
/// so nothing is decided that can't be changed later, and leaving them off just means being asked at the moment it matters.
class ReadingChoices extends StatelessWidget {
  const ReadingChoices({
    required this.consent,
    this.phonePatterns,
    this.showMedia = true,
    super.key,
  });

  final ConsentController consent;

  /// When given, a switch for reading screen time and pickups on this phone is offered too.
  final PhonePatternsController? phonePatterns;

  /// Whether the voice and face switches are shown: only for someone who chose voice and video.
  final bool showMedia;

  @override
  Widget build(BuildContext context) {
    final phone = phonePatterns;
    return ListenableBuilder(
      listenable: phone == null ? consent : Listenable.merge([consent, phone]),
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (phone != null) ...[
            const _SectionHeading('STAYS ON THIS PHONE'),
            _ChoiceGroup(
              children: [
                _ChoiceRow(
                  key: const ValueKey('onboarding-phone-patterns'),
                  icon: Icons.phone_android_rounded,
                  color: const Color(0xFF4F8A52),
                  title: 'Phone patterns',
                  detail:
                      'Screen time, pickups, and most-used apps stay local for trends and goals. '
                      'Android asks for usage access.',
                  value: phone.status != PhonePatternsStatus.off,
                  onChanged: (on) => on ? phone.turnOn() : phone.turnOff(),
                ),
              ],
            ),
            if (showMedia) const SizedBox(height: 16),
          ],
          ...[
            const _SectionHeading('ON-DEVICE READINGS'),
            _ChoiceGroup(children: _mediaTiles()),
          ],
        ],
      ),
    );
  }

  List<Widget> _mediaTiles() => [
    _ChoiceRow(
      key: const ValueKey('onboarding-consent-voice'),
      icon: Icons.graphic_eq_rounded,
      color: const Color(0xFFD9674A),
      title: 'Notice how I sound',
      detail:
          'Estimate tone on this phone from words and voice. Private journals are excluded. Sharing chat tone is off by default.',
      value: consent.isGranted(ConsentKey.emotionEstimate),
      onChanged: (on) => on
          ? consent.grant(ConsentKey.emotionEstimate)
          : consent.decline(ConsentKey.emotionEstimate),
    ),
    if (showMedia)
      _ChoiceRow(
        key: const ValueKey('onboarding-consent-face'),
        icon: Icons.face_retouching_natural_rounded,
        color: const Color(0xFF6E73C8),
        title: 'Notice my face in video',
        detail: consent.isGranted(ConsentKey.emotionEstimate)
            ? 'Estimate expressions on this phone. Frames are never saved or uploaded.'
            : 'Turn on "Notice how I sound" first. Frames are never saved.',
        enabled: consent.isGranted(ConsentKey.emotionEstimate),
        value: consent.isGranted(ConsentKey.faceFeatures),
        onChanged: (on) => on
            ? consent.grant(ConsentKey.faceFeatures)
            : consent.decline(ConsentKey.faceFeatures),
      ),
  ];
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.0,
          color: AppColors.mutedInk,
        ),
      ),
    );
  }
}

class _ChoiceGroup extends StatelessWidget {
  const _ChoiceGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFEDE4D2)),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              const Divider(
                height: 1,
                thickness: 1,
                indent: 48,
                color: Color(0xFFF2ECDD),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.detail,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    super.key,
  });

  final bool enabled;
  final IconData icon;
  final Color color;
  final String title;
  final String detail;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      child: Row(
        children: [
          Icon(icon, color: enabled ? color : AppColors.mutedInk, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: enabled ? AppColors.ink : AppColors.mutedInk,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: const TextStyle(
                    color: AppColors.mutedInk,
                    fontSize: 12,
                    height: 1.38,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          Switch(value: value, onChanged: enabled ? onChanged : null),
        ],
      ),
    );
  }
}

/// The state of the daily check-in reminder, shown in onboarding: what it will do, or that it is set.
class ReminderChoice extends StatelessWidget {
  const ReminderChoice({required this.controller, super.key});

  final ProfileController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final profile = controller.profile;
        final time = TimeOfDay(
          hour: (profile.reminderMinutes ~/ 60) % 24,
          minute: profile.reminderMinutes % 60,
        ).format(context);
        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(
                  profile.reminderEnabled
                      ? Icons.check_circle_outline_rounded
                      : Icons.notifications_none_rounded,
                  color: const Color(0xFFD9922B),
                  size: 23,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    profile.reminderEnabled
                        ? 'Set for $time daily. Change or stop it in Settings.'
                        : 'One gentle nudge a day, at a time you pick. Optional.',
                    key: const ValueKey('onboarding-reminder-status'),
                    style: const TextStyle(
                      color: AppColors.ink,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
