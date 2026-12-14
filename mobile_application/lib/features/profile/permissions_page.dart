import 'edge_setting.dart';
import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../core/widgets/detail_disclosure.dart';
import '../../services/app_permission_service.dart';
import '../../services/model_pack_store.dart';
import '../checkin/check_in_mode_page.dart';
import '../consent/consent_controller.dart';
import '../footprint/phone_patterns_controller.dart';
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
    super.key,
  });

  /// Injectable so the page can be exercised without the platform channel.
  final AppPermissionService? permissions;

  /// Injectable (tests): the consent ledger. Defaults to [CheckInModePage.consent].
  final ConsentController? consent;

  /// Injectable (tests): the on-device model stores. They default to the app-wide ones.
  final ModelPackStore? speechModels;
  final ModelPackStore? faceModels;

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
      body: HeroPageList(
        padding: EdgeInsets.zero,
        children: [
          const PageHero(
            scene: HeroScene.permissions,
            title: 'Permissions & privacy',
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const KitLabel('ANDROID PERMISSIONS'),
                Text(
                  'Android controls access. Tap a permission for details.',
                  style: TextStyle(color: colors.mutedInk),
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
                  for (final (id, title, granted, what, denied) in [
                    (
                      'notifications',
                      'Notifications',
                      _notifications,
                      'Gentle check-in reminders at the time you choose.',
                      'No reminders. Everything else still works.',
                    ),
                    (
                      'microphone',
                      'Microphone',
                      _microphone,
                      'Voice check-ins and voice conversations.',
                      'Text check-ins remain available.',
                    ),
                    (
                      'camera',
                      'Camera',
                      _camera,
                      'Video journals and video calls. Frames are read live and never saved.',
                      'No camera in calls or journals.',
                    ),
                  ])
                    DetailDisclosure(
                      key: ValueKey('permission-$id'),
                      title: title,
                      status: Text(
                        granted ? 'Allowed' : 'Not allowed',
                        style: TextStyle(
                          color: granted
                              ? const Color(0xff307060)
                              : colors.mutedInk,
                        ),
                      ),
                      child: Text(
                        granted ? what : denied,
                        style: TextStyle(color: colors.mutedInk, height: 1.5),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _openSettings,
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: const Text('Open Android settings'),
                    ),
                  ),
                  if (widget.phonePatterns != null) ...[
                    const SizedBox(height: 10),
                    PhonePatternsCard(controller: widget.phonePatterns!),
                  ],
                ],
                if (consent != null) ...[
                  const KitLabel('YOUR CHOICES'),
                  DetailDisclosure(
                    title: 'Sharing and readings',
                    child: _ConsentCard(consent: consent),
                  ),
                ],
                const KitLabel('MODELS ON THIS PHONE'),
                EdgeSetting(
                  speech: widget.speechModels,
                  legacyFace: widget.faceModels,
                  showLegacy: true,
                ),
                const KitLabel('WHERE YOUR DATA GOES'),
                const _DataFlowCard(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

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

        return Padding(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              row(
                Icons.graphic_eq_rounded,
                const Color(0xFFD9674A),
                'Notice how I sound',
                'Estimate tone from words and voice on this phone. Private journals are excluded.',
                ConsentKey.emotionEstimate,
              ),
              const Divider(height: 8, color: kitLine),
              row(
                Icons.face_retouching_natural_rounded,
                const Color(0xFF6E73C8),
                'Notice my face',
                'Estimate expressions on this phone. Frames are discarded. Also enables voice and text readings.',
                ConsentKey.faceFeatures,
              ),
              const Divider(height: 8, color: kitLine),
              row(
                Icons.chat_bubble_outline_rounded,
                const Color(0xFF4F8A52),
                'Share chat tone with Sol',
                'Send a short, uncertain tone hint with new chat messages to help Sol reply. Also enables local readings. No journal or camera readings are included.',
                ConsentKey.chatToneHint,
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
    return const Column(
      key: ValueKey('leaves-device'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Private journals stay here. Your own server pairs by QR. Only managed servers use Firebase sign-in.',
          style: TextStyle(height: 1.5),
        ),
        SizedBox(height: 12),
        DetailDisclosure(
          title: 'Journal and history',
          child: Text(
            'Encrypted on this device and excluded from cloud backups. With permission, readings run here. Private entries are excluded.',
          ),
        ),
        DetailDisclosure(
          title: 'Online chat',
          child: Text(
            'Sends text to your companion server. Optional chat tone hints are separate from local readings. Local-only voice skips third-party cloud TTS.',
          ),
        ),
        DetailDisclosure(
          title: 'Voice and calls',
          child: Text(
            'Live calls stream audio to your server. Voice messages are transcribed here and send the words to Sol. Journal audio stays here.',
          ),
        ),
        DetailDisclosure(
          title: 'Face readings',
          child: Text(
            'Expression estimates run on this phone. Camera frames are never uploaded or saved.',
          ),
        ),
        DetailDisclosure(
          title: 'External sharing',
          child: Text(
            'Online connections use HTTPS or WSS. You decide whether to share reports you export.',
          ),
        ),
        DetailDisclosure(
          key: ValueKey('not-collected'),
          title: 'Outside these permissions',
          child: Text(
            'Location, contacts & call logs\nOther apps’ messages and notification contents\nAd IDs & third-party analytics',
            style: TextStyle(height: 1.6),
          ),
        ),
      ],
    );
  }
}
