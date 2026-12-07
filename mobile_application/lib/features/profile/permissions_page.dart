import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../services/app_permission_service.dart';
import '../../services/face_reading_choice.dart';
import '../../services/model_pack_store.dart';
import '../../services/phone_speech.dart';
import '../../services/stt_model_store.dart';
import '../models/on_device_model_widgets.dart';
import '../checkin/check_in_mode_page.dart';
import '../consent/consent_controller.dart';
import '../footprint/phone_patterns_controller.dart';
import 'data_ownership_section.dart';
import 'phone_patterns_card.dart';

/// What Solace can access, what it does with it, and what it never collects.
///
/// Android owns these permissions, so every row reports the real state and
/// offers a way to the system screen that changes it. Nothing here pretends the
/// app can switch an OS permission itself.
class PermissionsPage extends StatefulWidget {
  const PermissionsPage({
    this.permissions,
    this.consent,
    this.phonePatterns,
    this.speechModels,
    this.faceModels,
    this.faceChoice,
    super.key,
  });

  /// Injectable so the page can be exercised without the platform channel.
  final AppPermissionService? permissions;

  /// Injectable (tests): the consent ledger. Defaults to [CheckInModePage.consent].
  final ConsentController? consent;

  /// Injectable (tests): the on-device model stores. They default to the app-wide ones.
  final ModelPackStore? speechModels;
  final ModelPackStore? faceModels;
  final FaceReadingChoice? faceChoice;

  /// The opt-in phone patterns control. Without it the row is not shown.
  final PhonePatternsController? phonePatterns;

  @override
  State<PermissionsPage> createState() => _PermissionsPageState();
}

class _PermissionsPageState extends State<PermissionsPage> {
  AppPermissionService get _permissions =>
      widget.permissions ?? AppPermissionService.instance;

  bool _notifications = false;
  bool _microphone = false;
  bool _camera = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final notifications = await _permissions.notificationsGranted();
    final microphone = await _permissions.microphoneGranted();
    final camera = await _permissions.cameraGranted();
    if (!mounted) return;
    setState(() {
      _notifications = notifications;
      _microphone = microphone;
      _camera = camera;
      _loading = false;
    });
  }

  Future<void> _openSettings() async {
    final opened = await _permissions.openSystemSettings();
    if (!mounted) return;
    if (!opened) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Could not open system settings.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      return;
    }
    // The user may have changed something while away.
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final consent = widget.consent ?? CheckInModePage.consent;

    return Scaffold(
      backgroundColor: colors.background,
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          const PageHero(
            scene: HeroScene.permissions,
            title: 'Permissions & privacy',
            subtitle: 'What Solace can use, and where it goes.',
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const KitLabel('ON YOUR PHONE'),
                // The sentence that keeps this page honest: Android owns these, Solace only reports them.
                const KitCard(
                  padding: EdgeInsets.fromLTRB(14, 12, 14, 12),
                  color: Color(0xFFEEF6FA),
                  child: Row(
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 18,
                        color: Color(0xFF3F8FB5),
                      ),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Android owns these. Solace shows their state and links '
                          'to where they change.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                            color: Color(0xFF3A6A82),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                else ...[
                  _PermissionRow(
                    key: const ValueKey('permission-notifications'),
                    icon: Icons.notifications_none_rounded,
                    color: const Color(0xFFD98A12),
                    title: 'Notifications',
                    grants: 'Gentle check-in reminders at the time you choose.',
                    ifDenied: 'No reminders. Everything else still works.',
                    granted: _notifications,
                    onOpenSettings: _openSettings,
                  ),
                  const SizedBox(height: 10),
                  _PermissionRow(
                    key: const ValueKey('permission-microphone'),
                    icon: Icons.mic_none_rounded,
                    color: const Color(0xFFD9674A),
                    title: 'Microphone',
                    grants: 'Voice check-ins and voice conversations.',
                    ifDenied: 'Text check-ins only, with the same features.',
                    granted: _microphone,
                    onOpenSettings: _openSettings,
                  ),
                  const SizedBox(height: 10),
                  _PermissionRow(
                    key: const ValueKey('permission-camera'),
                    icon: Icons.videocam_outlined,
                    color: const Color(0xFF6E73C8),
                    title: 'Camera',
                    grants:
                        'Video journals and video calls. Frames are read live and never saved.',
                    ifDenied:
                        'No camera in calls or journals. Everything else still works.',
                    granted: _camera,
                    onOpenSettings: _openSettings,
                  ),
                  if (widget.phonePatterns != null) ...[
                    const SizedBox(height: 10),
                    PhonePatternsCard(controller: widget.phonePatterns!),
                  ],
                ],
                if (consent != null) ...[
                  const KitLabel('WHAT YOU AGREED TO'),
                  _ConsentCard(consent: consent),
                ],
                const KitLabel('MODELS ON THIS PHONE'),
                _OnDeviceModels(
                  speech: widget.speechModels ?? PhoneSpeech.store,
                  face: widget.faceModels ?? PhoneFace.store,
                  choice: widget.faceChoice ?? PhoneFace.choice,
                ),
                const KitLabel('WHERE YOUR DATA GOES'),
                const _DataFlowCard(),
                const DataOwnershipSection(),
                const SizedBox(height: 22),
                const Text(
                  'Solace is a reflection space, not a medical or clinical '
                  'provider.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    height: 1.5,
                    color: Color(0xFFA2988A),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The on-device models: optional extras that let this phone do some of the work itself. Downloaded once from the
/// person's own companion server, kept only on this phone, and removable here at any time.
class _OnDeviceModels extends StatelessWidget {
  const _OnDeviceModels({
    required this.speech,
    required this.face,
    required this.choice,
  });

  final ModelPackStore speech;
  final ModelPackStore face;
  final FaceReadingChoice choice;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const KitCard(
          key: ValueKey('models-intro'),
          padding: EdgeInsets.fromLTRB(14, 12, 14, 12),
          color: Color(0xFFEEF6FA),
          child: Row(
            children: [
              Icon(
                Icons.phone_android_rounded,
                size: 18,
                color: Color(0xFF3F8FB5),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Optional. Without them, everything runs through your server, '
                  'as before. Each is downloaded once from your own server and '
                  'can be removed here.',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                    color: Color(0xFF3A6A82),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        OnDeviceModelCard(
          store: speech,
          keyPrefix: 'speech-model',
          icon: Icons.graphic_eq_rounded,
          color: const Color(0xFFD9674A),
          title: 'Offline transcription',
          what:
              'Writes your voice and video journals down on this phone, with no server or internet. '
              'Words are safety-checked here straight away. When the server is back it adds how the entry '
              'sounded; the words stay as the phone wrote them.',
          sizeText:
              'About ${SttModelStore.approximateMegabytes} MB. Removing it frees the space; voice journals '
              'then wait for the server.',
          removeTitle: 'Remove offline transcription?',
          removeBody:
              'Voice and video journals will wait for the server to write them down. '
              'Download it again any time.',
        ),
        if (PhoneFace.pipelineReady) ...[
          const SizedBox(height: 10),
          OnDeviceModelCard(
            store: face,
            keyPrefix: 'face-model',
            icon: Icons.face_retouching_natural_rounded,
            color: const Color(0xFF6E73C8),
            title: 'Camera models',
            what:
                'Reads your face on this phone for video journals. Only numbers about your expressions '
                'leave the phone, never pictures. Without them, the server reads your face from the video '
                'frames, as before.',
            sizeText:
                'About ${FaceModelStore.approximateMegabytes} MB. Removing it frees the space; the server '
                'reads your face again.',
            removeTitle: 'Remove the camera models?',
            removeBody:
                'The server will read your face from the video frames, as before. '
                'Download the models again any time.',
            extra: FaceReadingChoiceControl(choice: choice),
            onRemoved: () => choice.set(FaceReadingPlace.server),
          ),
        ],
      ],
    );
  }
}

/// The in-app choices (what Solace may read or send), as switches the person can flip back at any time.
class _ConsentCard extends StatelessWidget {
  const _ConsentCard({required this.consent});

  final ConsentController consent;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: consent,
      builder: (context, _) {
        Widget row(
          IconData icon,
          Color color,
          String title,
          String sub,
          ConsentKey key,
        ) {
          return SettingRow(
            icon: icon,
            color: color,
            title: title,
            subtitle: sub,
            trailing: Switch(
              key: ValueKey('agree-${key.key}'),
              value: consent.isGranted(key),
              onChanged: (v) async {
                if (v) {
                  final parent = key.parent;
                  if (parent != null && !consent.isGranted(parent)) {
                    await consent.grant(parent);
                  }
                  await consent.grant(key);
                } else {
                  await consent.revoke(key);
                }
              },
            ),
          );
        }

        return KitCard(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Column(
            children: [
              row(
                Icons.graphic_eq_rounded,
                const Color(0xFFD9674A),
                'Notice how I sound',
                'Reads voice & text for mood in memory. Off keeps journals local; chat still works.',
                ConsentKey.emotionEstimate,
              ),
              const Divider(height: 8, color: kitLine),
              row(
                Icons.face_retouching_natural_rounded,
                const Color(0xFF6E73C8),
                'Notice my face',
                'Camera only when active, never saved. Also turns on "Notice how I sound".',
                ConsentKey.faceFeatures,
              ),
              const Divider(height: 8, color: kitLine),
              row(
                Icons.person_outline_rounded,
                const Color(0xFF4F8A52),
                'Share a short profile with Sol',
                'Shares your brief profile and learned facts so replies fit you.',
                ConsentKey.profileSnippet,
              ),
              const Divider(height: 8, color: kitLine),
              row(
                Icons.bookmark_border_rounded,
                const Color(0xFFB57A12),
                'Let Sol remember moments',
                'Shares only the kept moments you chose, when relevant to chat.',
                ConsentKey.memoryMoments,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Compact, scannable map of what stays on the phone, what reaches the server,
/// and what Solace never collects.
class _DataFlowCard extends StatelessWidget {
  const _DataFlowCard();

  @override
  Widget build(BuildContext context) {
    return KitCard(
      key: const ValueKey('leaves-device'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _FlowLine(
            icon: Icons.smartphone_rounded,
            color: Color(0xFF4F8A52),
            title: 'Journal & history',
            tag: 'STAYS',
            text: 'Encrypted on this device; left out of cloud backups.',
          ),
          const Divider(height: 18, color: kitLine),
          const _FlowLine(
            icon: Icons.chat_bubble_outline_rounded,
            color: Color(0xFFD98A12),
            title: 'Online chat',
            tag: 'SENT',
            text:
                'Sends text to your companion server. Local-only voice skips third-party cloud TTS.',
          ),
          const Divider(height: 18, color: kitLine),
          const _FlowLine(
            icon: Icons.mic_none_rounded,
            color: Color(0xFFD9674A),
            title: 'Voice & calls',
            tag: 'SENT',
            text:
                'Sends audio to your server unless offline speech is downloaded.',
          ),
          const Divider(height: 18, color: kitLine),
          const _FlowLine(
            icon: Icons.videocam_outlined,
            color: Color(0xFF6E73C8),
            title: 'Face reading',
            tag: 'LIVE',
            text:
                'Sends live frames (or on-phone features) only while on; never saved.',
          ),
          const Divider(height: 18, color: kitLine),
          const _FlowLine(
            icon: Icons.groups_2_outlined,
            color: Color(0xFF4F8A52),
            title: 'External sharing',
            tag: 'NEVER',
            text:
                'HTTPS/WSS only. Never shared with third parties or clinicians.',
          ),
          const SizedBox(height: 14),
          Container(
            key: const ValueKey('not-collected'),
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            decoration: BoxDecoration(
              color: const Color(0xFFEBF7EB),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFD3E8D3)),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.shield_outlined,
                      size: 15,
                      color: Color(0xFF3F823B),
                    ),
                    SizedBox(width: 6),
                    Text(
                      'NEVER COLLECTED',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.1,
                        color: Color(0xFF3F823B),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _NeverChip(
                      icon: Icons.location_off_outlined,
                      label: 'Location, contacts & call logs',
                    ),
                    _NeverChip(
                      icon: Icons.visibility_off_outlined,
                      label: 'App, message & notification contents',
                    ),
                    _NeverChip(
                      icon: Icons.ads_click_outlined,
                      label: 'Ad IDs & third-party analytics',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FlowLine extends StatelessWidget {
  const _FlowLine({
    required this.icon,
    required this.color,
    required this.title,
    required this.tag,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String tag;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IconTile(icon: icon, color: color, size: 36),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: kitInk,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusPill(tag, color: color),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                text,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.38,
                  color: Color(0xFF6E5F4A),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _NeverChip extends StatelessWidget {
  const _NeverChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFCDE3CD)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: const Color(0xFF3F823B)),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF365E33),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One permission: real state, what it buys, and what happens without it.
class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.grants,
    required this.ifDenied,
    required this.granted,
    required this.onOpenSettings,
    super.key,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String grants;
  final String ifDenied;
  final bool granted;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    return KitCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconTile(icon: icon, color: color),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: kitInk,
                  ),
                ),
              ),
              granted
                  ? const StatusPill('Allowed', color: Color(0xFF3F823B))
                  : const StatusPill('Not allowed', color: Color(0xFF7A6E5D)),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            granted ? grants : ifDenied,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.45,
              color: Color(0xFF7B6A55),
            ),
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onOpenSettings,
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFF96620C),
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 34),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 15),
              label: const Text(
                'Change in system settings',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
