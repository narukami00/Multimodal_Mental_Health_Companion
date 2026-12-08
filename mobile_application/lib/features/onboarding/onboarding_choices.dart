import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/theme/app_theme.dart';
import '../../services/model_pack_store.dart';
import '../../services/phone_speech.dart';
import '../../services/face_reading_choice.dart';
import '../../services/stt_model_store.dart';
import '../consent/consent_controller.dart';
import '../footprint/phone_patterns_controller.dart';
import '../models/on_device_model_widgets.dart';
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
          if (showMedia) ...[
            const _SectionHeading('SENT TO COMPANION SERVER (OPT-IN)'),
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
          'Reads words and voice once for a rough mood guess you can edit. Audio is never kept.',
      value: consent.isGranted(ConsentKey.emotionEstimate),
      onChanged: (on) => on
          ? consent.grant(ConsentKey.emotionEstimate)
          : consent.decline(ConsentKey.emotionEstimate),
    ),
    _ChoiceRow(
      key: const ValueKey('onboarding-consent-face'),
      icon: Icons.face_retouching_natural_rounded,
      color: const Color(0xFF6E73C8),
      title: 'Notice my face in video',
      detail: consent.isGranted(ConsentKey.emotionEstimate)
          ? 'Camera frames are read live and never saved. Can run on this phone with camera models.'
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

/// Offers the downloads that let voice and video journals work without the server. Optional: it says plainly that the
/// download needs the companion server to be on right now, and that it can wait.
class OfflineModelChoices extends StatelessWidget {
  const OfflineModelChoices({
    this.speech,
    this.face,
    this.choice,
    this.offerFace = true,
    super.key,
  });

  final ModelPackStore? speech;
  final ModelPackStore? face;
  final FaceReadingChoice? choice;

  /// Whether the camera models are offered too (only when the person allows their face to be read).
  final bool offerFace;

  @override
  Widget build(BuildContext context) {
    final faceChoice = choice ?? PhoneFace.choice;
    return Column(
      children: [
        OnDeviceModelsPanel(
          key: ValueKey(
            'models-panel-face-$offerFace',
          ), // its rows are fixed when it starts, so a new set is a new panel
          rows: [
            OnDeviceModelRow(
              store: speech ?? PhoneSpeech.store,
              keyPrefix: 'offline-model',
              icon: Icons.graphic_eq_rounded,
              color: const Color(0xFFD9674A),
              title: 'Offline transcription',
              offer:
                  'Downloads directly from Hugging Face (~${SttModelStore.approximateMegabytes} MB). Works offline with no server or account.',
              onText: () =>
                  'Ready. Voice and video entries work without the server.',
              removeTitle: 'Remove offline transcription?',
              removeBody:
                  'Voice and video entries will wait for the server to write them down. '
                  'Download again any time.',
            ),
            if (offerFace && PhoneFace.pipelineReady)
              OnDeviceModelRow(
                store: face ?? PhoneFace.store,
                keyPrefix: 'face-model',
                icon: Icons.face_retouching_natural_rounded,
                color: const Color(0xFF6E73C8),
                title: 'Read my face on this phone',
                offer:
                    'Downloads detector & landmarker publicly + camera encoder from your server (~${FaceModelStore.approximateMegabytes} MB). Only numbers leave, never pictures.',
                onText: () => faceChoice.place == FaceReadingPlace.phone
                    ? 'Ready. Your face is read on this phone; only numbers leave it.'
                    : 'On this phone, but your server still reads your face. Switch in Permissions & privacy.',
                removeTitle: 'Remove the camera models?',
                removeBody:
                    'Your server will read your face, with video frames sent to it. '
                    'Download again any time.',
                onInstalled: () => faceChoice.set(FaceReadingPlace.phone),
                onRemoved: () => faceChoice.set(FaceReadingPlace.server),
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          'Optional — download or remove anytime in Permissions & privacy.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            height: 1.4,
            color: AppColors.mutedInk,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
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
